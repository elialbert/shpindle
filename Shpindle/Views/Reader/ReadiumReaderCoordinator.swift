// Purpose: Feature #42 — navigator-delegate + DebugBridge coordinator for the
// Readium EPUB host. Conforms to `EPUBNavigatorDelegate` (position + settle +
// highlight-decoration restore) and (DEBUG) `ReadiumNavigatorEvaluating` (the
// eval seam). Extracted from `ReadiumEPUBHost.swift` (Gate-4 WI-9a: file-size
// split) so the host View, the representable, and the coordinator each live in
// their own file as the Readium engine grows through WI-10+.
//
// @coordinates-with ReadiumEPUBHost.swift, ReadiumNavigatorRepresentable.swift,
//   ReadiumEPUBHost+Navigation.swift, ReadiumDebugProbe.swift (DEBUG)

#if canImport(UIKit)
import SwiftUI
import UIKit
import QuartzCore
import WebKit
import OSLog
// Still needed (checked in task 0114): `Publication` is not Sendable, and the
// link follow sends it into an async `locate(link)` call.
@preconcurrency import ReadiumShared
import ReadiumNavigator

@MainActor
final class ReadiumReaderCoordinator: NSObject {
    let fingerprintKey: String
    let readerToken: UUID
    // Not `private`/`fileprivate` so the WI-9a `+Navigation` extension's nav
    // methods can log a no-navigator dispatch.
    let log = TailLogger(subsystem: "com.elialbert.shpindle", category: "ReadiumEPUB")

    /// Weak — the navigator is owned by the SwiftUI representable's controller
    /// lifecycle; the coordinator must not keep it alive past the host. Exposed
    /// (not `private`) so the WI-9a `+Navigation` extension's nav methods can
    /// dispatch `goForward` / `goBackward` / `go(to:)` to the live navigator.
    weak var boundNavigator: EPUBNavigatorViewController?
    var readerTapObserver: InputObservableToken?
    let readerBridge = ReaderBridgeRuntime()
    var webFrameProbeID: UUID?
    var linkTapGuard = ReaderLinkTapGuard()
    var linkRects: ReaderLinkRects?
    var imageLoadTask: Task<Void, Never>?
    var pageTurns: PageTurnDriver?
    /// Task 0206: how the turn under way waits for its new page to be drawn.
    let pageTurnPaint = PageTurnPaintWait()
    /// Reads the same live settings store as the Display sheet.
    let pageTurnHaptic: PageTurnHaptic
    var pageTurnPan: UIPanGestureRecognizer?
    /// Slide direction of the drag in progress.
    var pageTurnPanSign: CGFloat = -1
    /// Task 0228: the drag in progress began while a sheet covered the page; the
    /// pan holds it (so the web view cannot page natively) and turns nothing.
    var pageTurnPanSwallowed = false
    /// Task 0249: the drag in progress set off up or down the page: judged when it ends.
    var pageTurnPanBeganVertical = false
    var isChromeVisible = false
    /// Task 0023: when true, disables page-turn taps, swipes, text selection, and link taps.
    var isDrawModeActive = false
    /// Task 0023: rendered screen-page measurement state for §6 ink page resolution.
    var lastRenderedHref: String?
    var inkPaginationGeneration = 0
    var inkPaginationTask: Task<Void, Never>?
    var onRenderedPaginationChange: (@MainActor @Sendable (String, InkRenderedPageMetrics) -> Void)?
    /// Task 0026: ink rendered inside the navigator view (see `+InkLayer`).
    var inkLayerMount: InkLayerMount?

    /// WI-7 photo/custom-background compositing: when true, `setupUserScripts`
    /// injects a transparent-`:root` style into each spine WebView so the
    /// composited `ThemeBackgroundView` behind the navigator shows through (set by
    /// the representable; mutate via `setTransparentBackground` for live toggles).
    /// Default `false` keeps the opaque theme-color path unchanged.
    var transparentBackground = false

    /// Task 0007: per-side extra top/bottom inset that makes the text block a
    /// whole number of lines (see `+LineFit`).
    var lineFitExtra: CGFloat = 0
    var rotationObserver: NSObjectProtocol?
    var layoutPerformance: ReaderPerformance?
    var foregroundPerformance: ReaderPerformance?
    var foregroundWatchdog: Task<Void, Never>?
    var foregroundResignObserver: NSObjectProtocol?
    #if DEBUG
    static var webFrameProbeCalls = 0
    #endif
    #if DEBUG
    /// Task 0173: content-anchor checks that found the anchor off the page.
    var anchorInvariantFailuresForTests = 0
    var anchorChecksForTests: [ContentAnchorCheck] = []
    var openingPerformance: ReaderPerformance?
    let performanceDocuments = NSMapTable<WKWebView, NSURL>.weakToStrongObjects()
    /// Task 0127: saved, restored and shown positions of a reopen, for the log.
    var reopenDiagnostics = ReaderReopenDiagnostics()
    #endif
    /// Bumped whenever a pending measurement must be discarded (new refit,
    /// inset applied, detach).
    var lineFitGeneration = 0
    /// Whether the last line-fit run got a measurement (task 0139: a restore
    /// retries one that went unanswered before uncovering).
    var lineFitLastRunMeasured = true
    var lineFitTask: Task<Void, Never>?
    /// Task 0149: which line-fit runs may start, and the one held back.
    var lineFitGate = LineFitRefitGate()
    #if DEBUG
    /// Tests: true while a delayed (rotation/prefs) refit is waiting to measure.
    var lineFitDelayPending: Bool { lineFitGate.delayedPending }
    #endif
    /// Task 0149: waits for CSS that lands after an early settings pull.
    var lineFitLateWatch: Task<Void, Never>?
    /// The chapter that watch is for.
    var lineFitLateWatchHref: String?
    /// When that watch's window ends.
    var lineFitLateWatchDeadline: ContinuousClock.Instant?
    #if DEBUG
    /// Test seam: the late watch's window, in place of the settings wait.
    var lateWatchWindowForTests: Duration?
    /// Test seam: a line-fit run waits here after its bridge wait, before it measures.
    var lineFitHoldForTests: (@MainActor () async -> Void)?
    /// Refits run because the chapter changed under a delayed one.
    var lineFitFollowUpsForTests = 0
    /// Refits run because the typography changed after an early settings pull.
    var lateTypographyRefitsForTests = 0
    /// How each line-fit run that got to a result measured.
    var lineFitRunsForTests: [LineFitRunRecord] = []
    #endif
    var lastFitPreferences: EPUBPreferences?
    /// Task 0081: the layout typography line fits are remembered under.
    var typographySignature: String?

    /// Task 0047: the saved position being reopened, until its page is
    /// uncovered (see `+Restore`; Readium places it, task 0173).
    var restoreTarget: ReadiumShared.Locator?
    /// Task 0197: counts relocations, so an end-of-book check that finishes
    /// after the reader moved on is dropped.
    var endCheckGeneration = 0
    /// Task 0198: the restore is a relayout's (a width change after the
    /// open), which ends on Readium's place rather than on `restoreTarget`.
    var isRelayoutRestore = false
    var restoreTask: Task<Void, Never>?
    /// The restore's own move while it runs: Readium refuses a turn or jump
    /// made during another move, so those wait for it (see `goForRestore`).
    var restoreGo: Task<Bool, Never>?
    /// How long a cover waits for a restore to end. Tests shorten it. The render
    /// UI tests lengthen it (DEBUG env `SHPINDLE_REVEAL_FALLBACK_SECS`) so a loaded
    /// host's slow restore is waited out instead of being uncovered on the wrong page.
    var revealFallbackDelay: UInt64 = ReadiumReaderCoordinator.defaultRevealFallbackDelay
    static var defaultRevealFallbackDelay: UInt64 {
        #if DEBUG
        if let text = ProcessInfo.processInfo.environment["SHPINDLE_REVEAL_FALLBACK_SECS"],
           let seconds = UInt64(text), (1...600).contains(seconds) {
            return seconds * 1_000_000_000
        }
        #endif
        return 10_000_000_000
    }
    /// How many page scripts in a row have run out of time (see `+Script`).
    var unansweredScripts = 0
    var isScriptUnanswered: Bool { unansweredScripts > 0 }
    /// Where line fits are remembered. Tests use their own.
    var lineFitDefaults = UserDefaults.standard
    /// The last position passed on to the host.
    var lastDeliveredLocation: ReadiumShared.Locator?
    /// False until the first reveal: only the opening page waits for its highlights.
    var hasRevealedPage = false
    /// Task 0242: what the position trace remembers (see `+PositionTrace`).
    var positionTrace = PositionTraceState()
    var widthObservation: NSKeyValueObservation?
    /// Task 0173: shows the ink again after a width change (see `+Restore`).
    var inkRevealTask: Task<Void, Never>?
    var observedWidth: CGFloat = 0
    /// Task 0050: uncovers the page if a restore never ends.
    var revealFallbackTask: Task<Void, Never>?
    /// Task 0077: the last-page picture shown until the page is uncovered.
    weak var snapshotModel: OpenSnapshotModel?

    /// Bug #340: the current theme's selection-wash colors as CSS color
    /// strings (set by the representable on build + every theme change;
    /// `+SelectionStyle` sanitizes before any JS interpolation). Empty =
    /// no themed selection injected.
    var selectionAccentCSS = ""
    var selectionTextCSS = ""
    /// Task 0152: link colours + image brightness on the page (`+LowLight`).
    let lowLight = EPUBLowLightInjector()

    /// WI-9a: the host-owned navigation sink. `attach` binds this coordinator's
    /// nav methods into it; `detach` clears it so a late page-turn / jump intent
    /// no-ops after teardown. Optional because a non-nav call site (DebugBridge
    /// eval seam construction) need not supply one.
    let navCommander: ReadiumNavCommander?

    /// WI-6: forwards `locationDidChange` to the host VM's debounced save.
    /// Dropped in `detach()` so no stale callback fires after teardown.
    private var onLocationChange: (@MainActor @Sendable (ReadiumShared.Locator) -> Void)?

    /// WI-8 (new-highlight): forwards a finalized text `Selection` to the host so
    /// it can surface the designed `SelectionPopoverView` (color picker) and
    /// create a highlight from the chosen color. Set from the representable;
    /// dropped in `detach()` so no stale callback fires after teardown.
    private var onSelection: (@MainActor (Selection, CGRect?) -> Void)?

    /// WI-8: the highlight adapter bound to this navigator. Detached on teardown
    /// so no stale decoration apply fires after the host leaves the hierarchy.
    let highlightAdapter: ReadiumDecorationHighlightAdapter

    #if DEBUG
    /// Test seam: when set, `evaluateJavaScriptValue` uses this instead of the
    /// real navigator's `evaluateJavaScript`, so the JSON-serialization contract
    /// is unit-testable without a rendered spine WebView. Returns the raw value
    /// Readium's `Result<Any, Error>.success` would carry (`nil` = JS undefined).
    var evaluatorForTests: ((String) async -> Any?)?
    /// Test seam: a page script (given its source) for which this is true
    /// never returns.
    var scriptHangsForTests: ((String) -> Bool)?
    /// Test seam: how long a page script may take before it counts as
    /// unanswered. A test that is not about stalls sets it high, so a loaded
    /// machine cannot trip the two-unanswered-scripts rule (task 0109).
    var scriptLimitForTests: UInt64?
    /// Test seam: every page script waits here before it runs, so a test can hold
    /// a restore still and release it when it chooses.
    var scriptGateForTests: (@MainActor () async -> Void)?
    #endif

    init(
        fingerprintKey: String,
        readerToken: UUID,
        onLocationChange: (@MainActor @Sendable (ReadiumShared.Locator) -> Void)? = nil,
        onRenderedPaginationChange: (@MainActor @Sendable (String, InkRenderedPageMetrics) -> Void)? = nil,
        // WI-8 (new-highlight): the host's selection sink — surfaces the designed
        // color-picker popover and creates a highlight on color tap. nil for a
        // non-highlight call site (DebugBridge eval seam construction).
        onSelection: (@MainActor (Selection, CGRect?) -> Void)? = nil,
        // Gate-4 round-1 Low: no default — the adapter MUST be the host-owned
        // instance the `HighlightCoordinator` drives, else `detach()` would clear
        // a different adapter than the one attached to the navigator. Explicit
        // param removes that footgun; every call site passes the host's adapter.
        highlightAdapter: ReadiumDecorationHighlightAdapter,
        // WI-9a: the host-owned nav sink the coordinator binds its nav methods
        // into on `attach`. nil for non-nav construction.
        navCommander: ReadiumNavCommander? = nil,
        pageTurnHaptic: PageTurnHaptic = PageTurnHaptic()
    ) {
        self.fingerprintKey = fingerprintKey
        self.readerToken = readerToken
        self.onLocationChange = onLocationChange
        self.onRenderedPaginationChange = onRenderedPaginationChange
        self.onSelection = onSelection
        self.highlightAdapter = highlightAdapter
        self.navCommander = navCommander
        self.pageTurnHaptic = pageTurnHaptic
        super.init()
    }

    func deliver(_ locator: ReadiumShared.Locator) {
        lastDeliveredLocation = locator
        onLocationChange?(locator)
        #if DEBUG
        reopenDiagnosticsDelivered()
        #endif
    }

    func attach(navigator: EPUBNavigatorViewController, restoring: ReadiumShared.Locator? = nil) {
        webFrameProbeID = nil
        self.boundNavigator = navigator
        #if DEBUG
        LiveReaderObjects.track(self, as: "epubCoordinator")
        LiveReaderObjects.track(navigator, as: "epubNavigator")
        #endif
        readerBridge.coordinator = self
        restoreTarget = restoring
        isRelayoutRestore = false
        if restoring != nil { bumpBridgeGeneration() }
        // Task 0058: before the first layout, so `initialLocation` lands in it.
        seedLineFit(on: navigator)
        if restoring != nil { coverPageUntilRestored(navigator) }
        #if DEBUG
        openingPerformance = ReaderOpenTrace.performance
        ReaderRenderRecorder.start(self)
        reopenDiagnosticsBegin(restoring: restoring)
        #endif
        positionTraceBegin(restoring: restoring)
        observeReaderTaps(on: navigator)
        observeRotationForLineFit()
        refitOnWidthChange(of: navigator)
        installPageTurns(on: navigator)
        pageTurnPan?.isEnabled = !isDrawModeActive
        // WI-9a: bind the host's nav sink to this coordinator's nav methods so
        // the host's `.readerNextPage` / `.readerPreviousPage` /
        // `.readerNavigateToLocator` observers drive the live navigator.
        navCommander?.bind(
            next: { [weak self] in self?.goToNextPage() },
            previous: { [weak self] in self?.goToPreviousPage() },
            // Its only caller is the cross-engine restore on open.
            navigate: { [weak self] locator in self?.navigate(to: locator, source: .restore) },
            clearSelection: { [weak self] in self?.clearActiveSelection() },
            seek: { [weak self] locator, source, trace, willGo in
                await self?.performNavigation(
                    to: locator, source: source, performance: trace, willGo: willGo) ?? false
            }
        )
        navCommander?.tracedNavigate = { [weak self] locator, source, trace in
            guard let self else { return trace.finish(completed: false) }
            navigate(to: locator, source: source, performance: trace)
        }
        navCommander?.isTwoPageLayout = { [weak self] in
            let size = self?.boundNavigator?.view.bounds.size ?? .zero
            return size.width > size.height
        }
        navCommander?.visibleProgressions = { [weak self] in
            self?.boundNavigator?.viewport.map { viewport in
                Dictionary(
                    viewport.resources.map { ($0.href.string, $0.progression) },
                    uniquingKeysWith: { first, _ in first })
            }
        }
        navCommander?.firstVisibleText = { [weak self] in
            await self?.firstVisibleText()
        }
        navCommander?.currentLocation = { [weak self] in self?.boundNavigator?.currentLocation }
        navCommander?.pageFirstText = { [weak self] in await self?.findFirstVisibleText() }
        navCommander?.bookmarkQuotesOnPage = { [weak self] probe in
            await self?.bookmarkQuotesOnPage(probe)
        }
        navCommander?.isFixedLayout = { [weak self] in
            self?.boundNavigator?.publication.metadata.layout == .fixed
        }
        navCommander?.navigateToBookmark = { [weak self] target, quote, trace in
            guard let self else { return trace.finish(completed: false) }
            navigateToBookmark(target, quote: quote, performance: trace)
        }
        navCommander?.readAloud = ReadAloudPageActions(
            shown: { [weak self] in self?.boundNavigator?.currentLocation },
            place: { [weak self] span, barTop in await self?.placeSpoken(span, barTop: barTop) },
            underline: { [weak self] quote, chapter in self?.underlineSpoken(quote, href: chapter) },
            turnForward: { [weak self] isCurrent in
                await self?.turnForwardForReadAloud(isCurrent: isCurrent) ?? false
            },
            jump: { [weak self] locator, fallback, isCurrent in
                await self?.jumpForReadAloud(to: locator, fallback: fallback, isCurrent: isCurrent) ?? false
            })
        navCommander?.onForeground = { [weak self] in self?.traceReturnToReader() }
        navCommander?.onHistoryMove = { [weak self] direction in
            self?.moveInHistory(direction)
        }
        navCommander?.onRefreshInkPagination = { [weak self] in
            self?.measureRenderedPagination(delay: 200_000_000)
        }
    }

    /// High (bug #252 lesson): host-teardown hook called from the
    /// representable's `dismantleUIViewController`. Clears this reader's
    /// DebugBridge registry slot (the slot holds the navigator `weak`, but the
    /// key/token + settle state otherwise linger until the weak ref nils — a
    /// reader-switch race in the verify harness; the legacy EPUB/Foliate slots
    /// get this from `unregister(_:)`, which the Readium host never triggers)
    /// and drops the navigator delegate + ref so no stale delegate callback
    /// fires after the host leaves the hierarchy.
    /// Task 0023: updates draw mode state and gates the page-turn pan recognizer + selection.
    func setDrawModeActive(_ active: Bool) {
        isDrawModeActive = active
        pageTurnPan?.isEnabled = !active
        if active {
            cancelImageLoad()
            boundNavigator?.clearSelection()
        }
    }

    func detach() {
        webFrameProbeID = nil
        positionTraceClose()
        #if DEBUG
        ReaderRenderRecorder.stop(self)
        reopenDiagnosticsClose()
        #endif
        restoreTask?.cancel()
        restoreTask = nil
        restoreTarget = nil
        isRelayoutRestore = false
        widthObservation = nil
        inkRevealTask?.cancel()
        inkRevealTask = nil
        inkLayerMount?.host.view.isHidden = false
        lastDeliveredLocation = nil
        ReaderOpenTrace.end(completed: false)
        layoutPerformance?.finish(completed: false)
        layoutPerformance = nil
        revealPage()
        // After `revealPage()`, which sets it: a reattach waits for highlights again.
        hasRevealedPage = false
        cancelImageLoad()
        if let readerTapObserver {
            boundNavigator?.removeObserver(readerTapObserver)
            self.readerTapObserver = nil
        }
        resetLineFit()
        linkRects = nil
        inkPaginationTask?.cancel()
        inkPaginationTask = nil
        inkPaginationGeneration += 1
        lastRenderedHref = nil
        onRenderedPaginationChange = nil
        removeInkLayer()
        if let rotationObserver { NotificationCenter.default.removeObserver(rotationObserver) }
        rotationObserver = nil
        endForegroundTrace(completed: false)
        #if DEBUG
        DebugReaderRegistry.shared.clearActiveReadiumNavigator(
            for: fingerprintKey, token: readerToken
        )
        #endif
        if let pageTurnPan {
            pageTurnPan.view?.removeGestureRecognizer(pageTurnPan)
            self.pageTurnPan = nil
        }
        pageTurns?.invalidate()
        pageTurns = nil
        boundNavigator?.delegate = nil
        boundNavigator = nil
        readerBridge.reset()
        onLocationChange = nil
        // WI-8 (new-highlight): drop the selection sink so a late
        // `shouldShowMenuForSelection` after teardown can't surface a popover.
        onSelection = nil
        // WI-9a: clear the nav sink so a late page-turn / jump intent no-ops
        // after teardown (mirrors the navigator-weak discipline above).
        navCommander?.clear()
        // WI-8: drop the adapter's navigator ref so no stale decoration apply
        // fires after teardown (mirrors the navigator-weak discipline above).
        highlightAdapter.detach()
    }
}

// MARK: - Navigator delegate

extension ReadiumReaderCoordinator: EPUBNavigatorDelegate {
    /// Task 0223: the viewport changes without a new locator when the font or size changes
    /// (Readium does not re-report an unchanged locator), so re-announce the visible range
    /// here for the Annotations sheet. A nil viewport announces "unknown".
    func navigator(_ navigator: any ViewportObservingNavigator, viewportDidChange viewport: NavigatorViewport?) {
        ReadiumPositionBroadcast.postVisibleRange(
            ReadiumPositionBroadcast.visibleRange(in: viewport, href: navigator.currentLocation?.href.string),
            readerToken: readerToken)
    }

    /// Task 0196: VoiceOver turns pages through Readium directly, not through
    /// `PageTurnDriver`; count it, so a bookmark-jump correction does not
    /// override it.
    func navigatorWillAccessibilityScroll(_ navigator: EPUBNavigatorViewController) {
        pageTurns?.noteExternalNavigation()
        PositionTrace.noteIntent(.programmatic("voiceOver"))
    }

    nonisolated func navigator(_ navigator: Navigator, presentError error: NavigatorError) {
        // Surfaced by Readium for resource-load errors; logged, not fatal.
        Task { @MainActor in
            self.log.error("ReadiumEPUB navigator error: \(String(describing: error), privacy: .public)")
        }
    }

    /// WI-8 (new-highlight): Readium fires this once when a text selection is
    /// finalized, carrying the `Selection` (its `locator.text` highlight/before/
    /// after quote + container-relative href + progression + the on-screen
    /// `frame`). We forward it to the host's selection sink, which surfaces the
    /// designed `SelectionPopoverView` color picker and creates a highlight on a
    /// color tap. We return `false` so Readium SUPPRESSES its own native edit
    /// menu — the designed popover is the sole selection-action surface (Gate-4
    /// audit: showing both is overlapping/undesigned UI; rule 51). This matches
    /// the legacy reader, which never shows the system selection menu either.
    func navigator(
        _ navigator: SelectableNavigator,
        shouldShowMenuForSelection selection: Selection
    ) -> Bool {
        guard InkDrawModeGestureGate.allowsTextSelection(isDrawModeActive: isDrawModeActive) else {
            return false
        }
        cancelImageLoad()
        // `frame` is in the navigator view's space; the menu wants window space.
        let rect = boundNavigator.map { $0.view.convert(selection.frame ?? .null, to: nil) }
        onSelection?(selection, rect.flatMap { $0.isNull || $0.isEmpty ? nil : $0 })
        return false
    }

    func navigator(_ navigator: VisualNavigator, shouldNavigateToLink link: ReadiumShared.Link) -> Bool {
        linkTapGuard.linkActivated()
        guard InkDrawModeGestureGate.allowsLinkTap(isDrawModeActive: isDrawModeActive) else {
            return false
        }
        cancelImageLoad()
        if dismissChromeOnPageTap() { return false }
        guard let navigator = boundNavigator, navCommander != nil else { return true }
        // Take ownership of Readium's internal-link go(to:) so history commits
        // only for this jump, after the navigator accepts it.
        // The Back entry is the page the link was tapped on: read it now,
        // before the task and the async lookup, during which a page turn may finish.
        ReadiumLinkFollow.start(history: navCommander?.linkHistory) {
            navigator.currentLocation
        } resolve: { [weak navigator] in
            await navigator?.publication.locate(link)
        } jump: { [weak self, weak navigator] target, origin, tap in
            guard let self, let navigator, self.boundNavigator === navigator else { return false }
            return await self.performNavigation(
                to: target, source: .link, options: .init(), origin: origin, linkTap: tap)
        }
        return false
    }

    /// Task 0173: after a restore or a relayout, Readium reports where the
    /// content anchor is. DEBUG: it must be on the page on screen.
    func navigator(_ navigator: EPUBNavigatorViewController, didCheckContentAnchor check: ContentAnchorCheck) {
        #if DEBUG
        noteContentAnchor(check)
        #endif
    }

    /// Task 0252: an anchor read on another page than the location's was dropped.
    func navigator(
        _ navigator: EPUBNavigatorViewController, didDiscardContentAnchorOnPage anchorPage: Int, expectedPage: Int
    ) {
        PositionTrace.noteAnchorMismatch(anchorPage: anchorPage, page: expectedPage)
    }

    /// Task 0253: a page WebKit had replaced with an older one is back.
    func navigator(_ navigator: EPUBNavigatorViewController, didRepairRevert repair: PageRevertRepair) {
        PositionTrace.noteRevertRepaired(from: repair.from, to: repair.to, source: repair.source.rawValue)
    }

    func navigator(_ navigator: Navigator, presentExternalURL url: URL) {
        linkTapGuard.linkActivated()
        guard InkDrawModeGestureGate.allowsLinkTap(isDrawModeActive: isDrawModeActive) else { return }
        cancelImageLoad()
        if !dismissChromeOnPageTap(), UIApplication.shared.canOpenURL(url) {
            UIApplication.shared.open(url)
        }
    }

    func navigator(_ navigator: Navigator, locationDidChange locator: ReadiumShared.Locator) {
        // WI-6: forward the reported locator to the host VM's debounced save so
        // the reading position persists as the user navigates/scrolls.
        // Ignored during a restore or relayout: it may not be where they are.
        ReaderOpenTrace.mark("location")
        let trace = pageTurns?.navigationPerformance
        trace?.mark("location")
        let callbackStart = CACurrentMediaTime()
        defer { trace?.metric("locationCallbackWall", ms: (CACurrentMediaTime() - callbackStart) * 1000) }
        if let foreground = foregroundPerformance, let epub = navigator as? EPUBNavigatorViewController {
            foreground.mark("location")
            probeWebFrame(in: epub, trace: foreground)
        }
        // Task 0173: Readium attaches the content anchor to the locator; while
        // the reader has not moved it is the same anchor a relayout keeps on
        // screen. The page label and ink follow the new layout's progression;
        // the view model saves (and syncs) only a new anchor, so a relayout
        // writes nothing (`ReadiumEPUBReaderViewModel.save`).
        positionTraceRelocated(locator)
        if restoreTarget == nil {
            deliver(locator)
            scheduleEndOfBookCheck(for: locator)
        }
        // Task 0023: measure the actual rendered screen-page count of the active spine.
        let normalizedHref = InkAnchorBuilder.normalizeHref(locator.href.string)
        lastRenderedHref = normalizedHref
        addInkLayerViewIfNeeded()
        measureRenderedPagination(forHref: normalizedHref, delay: 0)
        // WI-7 (Gate-4 round-3): a spread just rendered — assert the AUTHORITATIVE
        // transparency state into its `localStorage` + style. This makes a fresh
        // navigator open correct even when a prior session left stale storage for
        // the same origin (the self-gating applier alone would honor the stale
        // value). Idempotent + cheap; the `+Transparency` extension owns it.
        syncTransparentState()
        refitLines()
        restoreAfterLineFit()
        refreshLinkRects()
        // Bug #340: assert the themed ::selection style into the freshly
        // rendered spread (same per-spread cadence as the transparency sync).
        syncSelectionStyle()
        // Task 0152: and the low-light link / image values.
        syncLowLightStyle()
        // WI-4 probe wiring: register the active navigator + signal settle the
        // first time a spine is rendered and a location is reported, so the
        // DebugBridge eval/settle probes (eval?bridge=epub) reach this host.
        #if DEBUG
        // Register the coordinator (not the navigator) — the coordinator is the
        // `ReadiumNavigatorEvaluating` conformer that holds the navigator + the
        // JSON-serializing eval seam.
        DebugReaderRegistry.shared.setActiveReadiumNavigator(
            self, for: fingerprintKey, token: readerToken
        )
        DebugReaderRegistry.shared.markReaderSettled(
            for: fingerprintKey, token: readerToken
        )
        if let epub = navigator as? EPUBNavigatorViewController {
            startDecorationProbeIfRequested(on: epub)
            traceDocumentIfNeeded(in: epub)
        }
        #endif
        if !isPageCovered, ReaderOpenTrace.performance != nil {
            ReaderOpenTrace.mark("uncoveredLocation")
            ReaderOpenTrace.end()
        }
        // Task 0178: an open without a saved place has no cover. Its first
        // location can arrive before the spread is shown; Readium holds the
        // neighbours until it is. (A no-op while the hold is off.)
        if !isPageCovered { releaseNeighbourPreload() }
    }
}

#if DEBUG
// MARK: - DebugBridge eval seam (WI-4)

extension ReadiumReaderCoordinator: ReadiumNavigatorEvaluating {
    /// Evaluate `script` on the navigator's currently-visible spine HTML and
    /// JSON-serialize the success value into raw bytes (mirrors the EPUB/Foliate
    /// `jsEvaluator` contract: `nil`/undefined → `null`, then `JSONSerialization`
    /// with `.fragmentsAllowed` so scalars/arrays/objects all splat cleanly).
    func evaluateJavaScriptValue(_ script: String) async throws -> Data {
        let raw: Any?
        if let stub = evaluatorForTests {
            raw = await stub(script)
        } else {
            guard let navigator = boundNavigator else {
                throw DebugReaderProbeError.evalUnsupported(format: "epub")
            }
            switch await navigator.evaluateJavaScript(script) {
            case let .success(value):
                raw = value
            case let .failure(error):
                throw error
            }
        }
        let normalized: Any = raw ?? NSNull()
        return try JSONSerialization.data(
            withJSONObject: normalized,
            options: [.fragmentsAllowed]
        )
    }
}
#endif

#endif
