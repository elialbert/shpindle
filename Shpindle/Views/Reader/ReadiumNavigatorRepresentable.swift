// Purpose: Feature #42 — `UIViewControllerRepresentable` bridging the Readium
// `EPUBNavigatorViewController` into SwiftUI for `ReadiumEPUBHost`. Builds the
// navigator once the publication is open, wires the coordinator (delegate +
// highlight adapter + nav commander), and tears down on dismantle. Extracted
// from `ReadiumEPUBHost.swift` (Gate-4 WI-9a: file-size split).
//
// @coordinates-with ReadiumEPUBHost.swift, ReadiumReaderCoordinator.swift,
//   ReadiumDecorationHighlightAdapter.swift

#if canImport(UIKit)
import SwiftUI
import UIKit
import WebKit
import ReadiumShared
#if DEBUG
@_spi(ShpindleTesting) import ReadiumNavigator
#else
import ReadiumNavigator
#endif

struct ReadiumNavigatorRepresentable: UIViewControllerRepresentable {
    let publication: Publication
    let preferences: EPUBPreferences
    let fingerprintKey: String
    let readerToken: UUID?
    /// WI-6: the restored reading position to open at, or nil to open at the
    /// start. Passed straight into `EPUBNavigatorViewController(initialLocation:)`.
    let initialLocation: ReadiumShared.Locator?
    /// Med-2: invoked (on the main actor, deferred past the current render
    /// pass) when `EPUBNavigatorViewController` init throws, so the host can
    /// flip to `.failed`. `@MainActor @Sendable` so capturing it into the
    /// deferral `Task` is clean under `SWIFT_STRICT_CONCURRENCY = complete`
    /// (Gate-4 round-2 Med).
    var onNavigatorInitFailure: (@MainActor @Sendable (String) -> Void)?
    /// WI-6: invoked with the navigator's reported locator on every
    /// `locationDidChange`, so the host's VM can debounce-save the position.
    /// `@MainActor @Sendable` so the coordinator can hold it across the
    /// navigator-delegate boundary under strict concurrency.
    var onLocationChange: (@MainActor @Sendable (ReadiumShared.Locator) -> Void)?
    /// Task 0023: invoked with measured rendered pagination for the active spine
    /// WebView on load, page turn, rotation, and font/typography changes.
    var onRenderedPaginationChange: (@MainActor @Sendable (String, InkRenderedPageMetrics) -> Void)?
    /// WI-8 (new-highlight): invoked with a finalized Readium text `Selection`
    /// when the user selects text, so the host can surface the designed
    /// `SelectionPopoverView` color picker and create a highlight. The coordinator
    /// binds this to its `shouldShowMenuForSelection` delegate callback.
    var onSelection: (@MainActor (ReadiumNavigator.Selection, CGRect?) -> Void)?
    /// WI-8: the host-owned highlight adapter, bound to the navigator in
    /// `makeUIViewController` and released in `dismantleUIViewController`. The
    /// adapter is a `DecorableNavigator` client; the host's `HighlightCoordinator`
    /// drives its restore / apply / remove.
    let highlightAdapter: ReadiumDecorationHighlightAdapter
    /// WI-9a: the host-owned navigation sink the coordinator binds its nav
    /// methods into on `attach`, so the host's page-turn / jump observers reach
    /// the live navigator (host → coordinator indirection, mirror of WI-8's
    /// host-owned-adapter wiring).
    let navCommander: ReadiumNavCommander
    /// WI-7 photo/custom-background compositing: when true, the navigator
    /// container view is forced `.clear` (Readium's spine WebViews are already
    /// clear) so the `ThemeBackgroundView` composited behind the navigator in the
    /// host shows through. Paired with a NIL `EPUBPreferences.backgroundColor`
    /// (no `--USER__backgroundColor` body rule injected). Default `false` keeps
    /// the opaque theme-color path unchanged.
    var transparentBackground: Bool = false

    /// Bug #340: the theme's selection-wash colors (CSS strings) + the accent
    /// `tintColor` driving the UIKit selection handles/caret. Threaded to the
    /// coordinator (CSS, injected per spread) and onto the navigator's view
    /// (tint inherits down to the lazily-created spread WKWebViews).
    var selectionAccentCSS: String = ""
    var selectionTextCSS: String = ""
    var selectionTintColor: UIColor?
    /// Task 0152: link colours + image brightness (Dark theme low light).
    var lowLightStyle: EPUBLowLightStyle = .off
    var isChromeVisible: Bool
    /// Task 0023: when true, gates off Readium taps, page-turn pans, text selection,
    /// and link navigation so finger drags exclusively draw/erase translucent ink.
    var isDrawModeActive: Bool = false
    let settingsStore: ReaderSettingsStore
    /// Task 0026: ink drawn inside the navigator view so page turns slide it.
    var inkLayer: InkPageLayerModel?
    /// Task 0077: dismissed when the page is uncovered; takes the next picture.
    var snapshotModel: OpenSnapshotModel?

    func makeCoordinator() -> ReadiumReaderCoordinator {
        ReadiumReaderCoordinator(
            fingerprintKey: fingerprintKey,
            readerToken: readerToken ?? UUID(),
            onLocationChange: onLocationChange,
            onRenderedPaginationChange: onRenderedPaginationChange,
            onSelection: onSelection,
            highlightAdapter: highlightAdapter,
            navCommander: navCommander,
            pageTurnHaptic: PageTurnHaptic(settingsStore: settingsStore)
        )
    }

    func makeUIViewController(context: Context) -> UIViewController {
        // WI-7: set BEFORE the navigator builds so the coordinator's
        // `setupUserScripts` (called as each spine WebView loads) injects the
        // transparent-`:root` style for the photo/custom-bg path.
        context.coordinator.transparentBackground = transparentBackground
        // Bug #340: seed the selection colors before the navigator builds so
        // the first spread's locationDidChange injects the themed wash.
        context.coordinator.selectionAccentCSS = selectionAccentCSS
        context.coordinator.selectionTextCSS = selectionTextCSS
        // Task 0152: seeded before the first spine web view sets up its scripts.
        context.coordinator.lowLight.update(lowLightStyle, in: nil)
        context.coordinator.isChromeVisible = isChromeVisible
        context.coordinator.setDrawModeActive(isDrawModeActive)
        // Bug #339: `editingActions` defaults to the FULL system set
        // (`EditingAction.defaultActions`), which surfaced the stock iOS edit
        // menu (Copy/Look Up/Translate) ALONGSIDE the designed selection card —
        // the coordinator's `shouldShowMenuForSelection → false` gates Readium's
        // `isEnabled` but the system menu items still pass `canPerformAction`
        // when listed here. An empty set makes `canPerformAction` false for
        // every selector, so the designed card (which has its own Copy) is the
        // SOLE selection surface. The selection→popover callback is unaffected:
        // it fires from the navigator's selection didSet, independent of this list.
        var config = EPUBNavigatorViewController.Configuration(
            preferences: preferences,
            editingActions: [],
            fontFamilyDeclarations: ReadiumEPUBReaderViewModel.bundledFontFamilyDeclarations()
        )
        // Task 0178: the neighbour preload hold stays OFF. Holding the
        // neighbouring spreads until the page is shown gave no faster open on
        // the iPhone 17 Pro simulator and made the first chapter-edge turn
        // after open ~0.8 s slower (a web view takes ~1.4 s to start, so the
        // parallel preload was nearly free). Turns that outrun the preload load
        // their page on demand either way. The coordinator still releases at
        // reveal, so turning the hold on is this one line (task 0185 may change
        // the trade-off). DEBUG UI tests turn it on to force on-demand loads.
        #if DEBUG
        config.holdsNeighbourPreloadUntilReleased =
            ProcessInfo.processInfo.arguments.contains("--hold-neighbour-preload")
        #endif
        config.decorationTemplates[ReadiumTeammateBadge.styleId] = ReadiumTeammateBadge.template
        config.decorationTemplates[ReadiumTeammateHighlight.styleId] = ReadiumTeammateHighlight.template
        do {
            ReaderPerformance.chapters = publication.readingOrder.count
            ReaderOpenTrace.performance?.chapterCount = publication.readingOrder.count
            ReaderOpenTrace.mark("navigatorStart")
            let navigator = try EPUBNavigatorViewController(
                publication: publication,
                initialLocation: initialLocation,
                config: config
            )
            navigator.delegate = context.coordinator
            #if DEBUG
            // Task 0202: the content-anchor round trip's share of a turn.
            navigator.didReadContentAnchor = { ms in ReaderPerformance.recordAnchorRoundTrip(ms: ms) }
            #endif
            context.coordinator.snapshotModel = snapshotModel
            snapshotModel?.capture = { [weak coordinator = context.coordinator] in
                coordinator?.captureOpenSnapshot()
            }
            snapshotModel?.hasSelection = { [weak coordinator = context.coordinator] in
                coordinator?.hasActiveSelection ?? false
            }
            // Before attach: the open seeds its line fit for this typography.
            context.coordinator.lastFitPreferences = preferences
            context.coordinator.typographySignature = ReaderLineFitMemory.signature(of: preferences)
            context.coordinator.attach(navigator: navigator, restoring: initialLocation)
            if let inkLayer { context.coordinator.installInkLayer(inkLayer, on: navigator) }
            // WI-8: bind the highlight adapter to the same navigator + the
            // publication's spine hrefs so stored decorations render on the live
            // spine. The spine hrefs let the adapter resolve a LEGACY stored href
            // (`chapter1.xhtml`) to Readium's container-relative form
            // (`OEBPS/chapter1.xhtml`) — without it Readium can't route the
            // decoration and it silently doesn't render (the migration
            // href-mismatch). The adapter already holds the restored set (the
            // host's coordinator called `restoreAll()` before the navigator
            // mounted), so `attach` re-submits it with resolved hrefs.
            highlightAdapter.attach(
                navigator: navigator,
                spineHrefs: publication.readingOrder.map(\.href)
            )
            // WI-7: make the navigator container transparent so a composited
            // ThemeBackgroundView shows through. Internal spine WebViews are
            // created lazily as spine items load, so `updateUIViewController`
            // re-applies as they appear.
            Self.applyTransparency(transparentBackground, to: navigator)
            // Bug #340: accent handles/caret — tintColor inherits down to the
            // lazily-created spread WKWebViews (#324's UITextView sibling).
            if let tint = selectionTintColor { navigator.view.tintColor = tint }
            // Bug #348: no system scroll indicator on the reading surface —
            // walk the navigator's spine webviews (private wrapping).
            ReaderScrollIndicatorPolicy.hideIndicators(in: navigator.view)
            ReaderOpenTrace.mark("navigator")
            return navigator
        } catch {
            ReaderOpenTrace.end(completed: false)
            context.coordinator.log.error(
                "ReadiumEPUB navigator init failed: \(String(describing: error), privacy: .public)"
            )
            // Med-2: a representable must return a controller synchronously, so
            // hand back an empty placeholder and route the failure into host
            // state on the next main-actor turn (mutating @State synchronously
            // here would be a "modifying state during view update" violation).
            // The host then swaps this placeholder for its `.failed` error view.
            let handler = onNavigatorInitFailure
            let message = String(describing: error)
            Task { @MainActor in handler?(message) }
            return UIViewController()
        }
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        // WI-7: the host body reads `settingsStore.theme` + `.typography` and
        // recomputes `preferences` on every Display-settings change, so this
        // re-submit applies the new theme/font/line-height to the live navigator
        // without a reopen.
        if let navigator = controller as? EPUBNavigatorViewController {
            // Gate-4 audit High: drive the transparency state through the
            // coordinator so a LIVE disable removes the injected style from
            // already-loaded spreads (not just future ones). No-ops when the flag
            // is unchanged.
            context.coordinator.setTransparentBackground(transparentBackground)
            // Bug #340: forward a live theme change to the selection wash +
            // handles. `syncSelectionStyle` re-asserts the (possibly new)
            // colors into the visible spread; future spreads read the stored
            // state via the persistent applier.
            // Task 0090: only when the colors changed. Every new selection
            // re-renders the host, and re-running the JS then re-appended the
            // `::selection` style (a style recalc) right before the menu showed;
            // `locationDidChange` still asserts it into each new spread.
            let selectionColorsChanged =
                context.coordinator.selectionAccentCSS != selectionAccentCSS
                || context.coordinator.selectionTextCSS != selectionTextCSS
            context.coordinator.selectionAccentCSS = selectionAccentCSS
            context.coordinator.selectionTextCSS = selectionTextCSS
            context.coordinator.isChromeVisible = isChromeVisible
            context.coordinator.setDrawModeActive(isDrawModeActive)
            if selectionColorsChanged { context.coordinator.syncSelectionStyle() }
            // Task 0152: a brightness change rewrites three CSS properties in
            // every loaded spread — no reload, no re-layout. No-op when unchanged.
            context.coordinator.setLowLightStyle(lowLightStyle)
            if let tint = selectionTintColor, navigator.view.tintColor != tint {
                navigator.view.tintColor = tint
            }
            // Bug #348: spine webviews mount LAZILY — re-apply the
            // no-indicator policy each update (idempotent + cheap), the
            // same posture as the transparency re-apply below.
            ReaderScrollIndicatorPolicy.hideIndicators(in: navigator.view)
            // The pref re-submit (theme/font/scroll) must run before the
            // container-view re-paint, since `submitPreferences` itself re-paints
            // the navigator view to `effectiveBackgroundColor`.
            if context.coordinator.lastFitPreferences != preferences {
                let previous = context.coordinator.lastFitPreferences
                let operation: ReaderPerformance.Operation
                if previous?.fontSize != preferences.fontSize {
                    operation = .fontSize
                } else if previous?.theme != preferences.theme || previous?.textColor != preferences.textColor
                            || previous?.backgroundColor != preferences.backgroundColor {
                    operation = .theme
                } else {
                    operation = .preferences
                }
                let trace = ReaderPerformance(operation)
                trace.recordAppearanceInput()
                navigator.submitPreferences(preferences)
                trace.mark("submitPreferences")
                // Task 0007: font size and spacing changes require a fresh line fit.
                context.coordinator.preferencesChanged(preferences)
                if let previous, ReadiumReaderCoordinator.requiresLayoutRefit(from: previous, to: preferences) {
                    context.coordinator.layoutPerformance?.finish(completed: false)
                    context.coordinator.layoutPerformance = trace
                } else {
                    context.coordinator.probeWebFrame(in: navigator, trace: trace)
                }
            }
            // WI-7: re-apply container/WebView opacity. Spine WebViews mount
            // lazily as the reader paginates, and a Display-settings change can
            // rebuild this representable with a new `transparentBackground` value.
            Self.applyTransparency(transparentBackground, to: navigator)
        }
    }

    /// WI-7 photo/custom-background compositing. Readium's spine `WKWebView`s are
    /// already `.clear` (`EPUBSpreadView`), but the navigator CONTAINER view is
    /// painted `settings.effectiveBackgroundColor.uiColor` on every preference
    /// submit (`EPUBNavigatorViewController` `apply(settings:)`). When a nil
    /// `backgroundColor` pref is in play that swatch is the theme color, which
    /// would occlude the composited `ThemeBackgroundView` behind. SYMMETRIC
    /// (Gate-4 audit Medium): when transparent, force the container view `.clear`;
    /// when opaque, restore `effectiveBackgroundColor` (the value Readium just
    /// re-applied via `submitPreferences`) + `isOpaque = true`, so a live disable
    /// does not leave a stale-clear navigator over a now-removed background.
    @MainActor
    private static func applyTransparency(
        _ transparent: Bool,
        to navigator: EPUBNavigatorViewController
    ) {
        if transparent {
            navigator.view.backgroundColor = .clear
            navigator.view.isOpaque = false
        } else {
            // Readium's `submitPreferences` (called just before this) already set
            // the container view to `effectiveBackgroundColor`; only the
            // `isOpaque` flag could be stale-false from a prior transparent pass.
            navigator.view.isOpaque = true
        }
        applyWebViewOpacity(transparent, in: navigator.view)
    }

    @MainActor
    private static func applyWebViewOpacity(_ transparent: Bool, in view: UIView) {
        for subview in view.subviews {
            if let webView = subview as? WKWebView {
                // Readium owns the WebView background (`.clear` in `EPUBSpreadView`);
                // only re-assert the `isOpaque` flag so an opaque-path WebView is
                // not left flagged transparent after a live disable. Leave the
                // `backgroundColor` to Readium (the html/body CSS owns the paint).
                webView.isOpaque = !transparent
            }
            applyWebViewOpacity(transparent, in: subview)
        }
    }

    /// High (bug #252 lesson): deterministic navigator + registry teardown when
    /// the representable leaves the hierarchy. The coordinator knows its own
    /// `(fingerprintKey, token)` — which the host cannot when `readerToken` was
    /// nil and the coordinator generated its own — so it owns the clear.
    static func dismantleUIViewController(
        _ controller: UIViewController,
        coordinator: ReadiumReaderCoordinator
    ) {
        coordinator.detach()
    }
}

/// Navigator-delegate + DebugBridge coordinator for the Readium EPUB host.
/// `final class` (not the SwiftUI view) so it survives view-body recomputation
/// and can hold the navigator + per-reader token. `@MainActor` because the
/// navigator and its WebViews are main-actor-isolated (feature #42 Med-4).

#endif
