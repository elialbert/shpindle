// Purpose: Feature #42 Phase 1 (WI-5) — SwiftUI host that renders an EPUB via
// the Readium Swift Toolkit `EPUBNavigatorViewController`. The only EPUB
// reader (task 0012). Owns the `ReadiumEPUBReaderViewModel` + the
// navigator-hosting representable via `@State`, opens the publication off-main
// in `.task`, and tears the reading session down in `.onDisappear` (bug #252
// lifecycle).
//
// Render scope (WI-5): open + render + scroll/paginate. WI-7: full live
// theme/font mapping — the body reads `ReaderSettingsStore.theme` +
// `.typography`, recomputes (always paged) `EPUBPreferences` on any change, and
// the representable re-submits them to the navigator. WI-7 photo/custom-bg
// compositing layers `ThemeBackgroundView` behind the navigator — wrapper +
// reload observers in `ReadiumEPUBHost+Background`. WI-8 highlight restore +
// create (selection → designed color popover → decoration) lives in
// `ReadiumEPUBHost+Highlights`. Loading + error states reuse the existing
// reader's `ProgressView` + failure message (no new UI chrome — rule 51).
//
// DebugBridge (WI-4 probe): the coordinator registers the active navigator on
// `navigator(_:locationDidChange:)` via `setActiveReadiumNavigator(_:for:token:)`
// and marks the reader settled, so `eval?bridge=epub` + settle probes reach the
// Readium spine WebView CU-free (the eval wiring is in ReaderContainerView's
// DEBUG `.onAppear`).
//
// @coordinates-with ReadiumEPUBReaderViewModel.swift, ReaderContainerView.swift,
//   ReadiumDebugProbe.swift (DEBUG)

#if canImport(UIKit)
import SwiftUI
import SwiftData
import UIKit
import OSLog
import ReadiumShared
import ReadiumNavigator

/// Owns `ReadiumEPUBReaderViewModel` lifecycle via @State and hosts the Readium
/// navigator.
struct ReadiumEPUBHost: View {
    /// Bug #345: drives session pause/resume so backgrounded time never
    /// counts toward the reading session.
    @Environment(\.scenePhase) var scenePhase

    let fileURL: URL
    let fingerprint: DocumentFingerprint
    /// WI-6: threaded so the VM can build a `PersistenceActor` for reading
    /// position save/restore.
    let modelContainer: ModelContainer
    let settingsStore: ReaderSettingsStore
    /// Bug #142 / WI-4: per-reader instance token threaded into the coordinator's
    /// registry registration so a stale callback from an outgoing reader cannot
    /// clobber an incoming probe binding.
    var readerToken: UUID?
    /// WI-10b: shared TTS service (from `ReaderContainerView`), observed by
    /// `+TTSFollow` to auto-advance the navigator. Optional → existing call sites compat.
    var ttsService: TTSService?
    /// Bug #299: the dispatcher's shared chrome-visibility (same source of truth
    /// as the top chrome) — gates the bottom chrome (scrubber + toolbar) this
    /// host mounts in its own `bottomOverlay`. Default `true` keeps existing test
    /// call sites compiling; the live dispatcher always passes its `isChromeVisible`.
    var isChromeVisible: Bool = true
    var progressChapterTitle: String? = nil
    /// Task 0023: when true, finger drags draw/erase translucent highlighter ink
    /// and all reader page-turn/selection/link gestures are gated off.
    var isDrawModeActive: Bool = false
    /// Task 0023: called when the user taps Done in the floating draw toolbar.
    var onExitDrawMode: (() -> Void)? = nil
    /// Task 0182: the top-right bookmark button's state; this host tells it
    /// about the page on screen.
    var bookmarks: ReaderBookmarkController? = nil
    @State var bookmarkToken: UUID?

    /// Not `private` — the `+Body` extension's `coreBody`/`openHostTask` read &
    /// write it (a `private` @State is file-scoped, invisible to an extension in
    /// another file).
    @State var viewModel: ReadiumEPUBReaderViewModel?
    /// WI-6: the restored Readium locator, loaded before the navigator mounts so
    /// it can be passed as `initialLocation`. nil = open at the start. Not
    /// `private` for the same `+Body`-extension-access reason as `viewModel`.
    @State var restoredLocator: ReadiumShared.Locator?
    /// WI-8: renders stored highlights as Readium decorations. Owned by the host
    /// (via @State) so the same instance is both attached to the live navigator
    /// (in the representable's `makeUIViewController`) and driven by the host's
    /// `HighlightCoordinator` restore / `.readerHighlightRemoved` observer.
    /// Non-`private` so the `+Highlights` extension reads it (WI-8 new-highlight).
    @State var highlightAdapter = ReadiumDecorationHighlightAdapter()
    /// WI-8: restore-on-open + create/remove plumbing through the shared
    /// highlight lifecycle (renderer = `highlightAdapter`). Built in `.task`
    /// once a `modelContainer` is available. Non-`private` for the `+Highlights`
    /// extension.
    @State var highlightCoordinator: HighlightCoordinator?
    /// WI-9a: host-owned navigation sink. The coordinator binds its nav methods
    /// on `attach`; the host's page-turn / jump observers post into it. Owned here
    /// so the instance survives body recomputation. Non-`private` so the
    /// `+Highlights` create handler can `clearSelection()` (WI-8 new-highlight).
    @State var navCommander = ReadiumNavCommander()
    /// WI-8 (new-highlight): single-entry token→Readium-`Selection` cache that
    /// round-trips a live selection through the designed `SelectionPopoverView`
    /// (the text-quote anchor can't ride a bare `TextSelectionInfo`). Mirrors the
    /// legacy `EPUBSelectionTokenCache`; wiring in `ReadiumEPUBHost+Highlights`.
    @State var readiumSelectionTokenCache = ReadiumSelectionTokenCache<Selection>()

    // MARK: - Bug #303: select → Note (annotation) parity

    // The Readium host had no `.readerAnnotationRequested` observer + no note
    // sheet, so a selection's "Note" action was a no-op (legacy EPUB + TXT/MD
    // mount it; Readium omitted it). Mirrors the legacy `pendingSelectionEvent`
    // round-trip; wiring lives in `ReadiumEPUBHost+Annotations`. Not `private`
    // so that extension can read/write them (`@State` can't live in an extension).

    /// Whether the first-class `AddNoteSheet` (designed surface — rule 51 reuse)
    /// is presented for an in-flight selection→Note request.
    @State var showReadiumNoteSheet = false
    /// The note text bound into `AddNoteSheet`; reset on each present.
    @State var readiumNoteText = ""
    /// The Readium `Selection` resolved from the annotation request token, held
    /// across the sheet's lifetime (the token is consumed on resolve, so the
    /// selection is stashed here — the same shape as legacy `pendingSelectionEvent`).
    @State var pendingReadiumNoteSelection: Selection?

    // MARK: - EPUB parser (spine hrefs for TTS follow + position broadcast)

    /// Shpindle's own EPUB parser, opened alongside the Readium open (see `+SpineParser`).
    @State var epubParser: EPUBParser?
    /// OPF-relative spine hrefs captured at parser open.
    @State var epubSpineHrefs: [String] = []
    /// The most recent Readium locator (captured in `onLocationChange`).
    @State var lastKnownReadiumLocator: ReadiumShared.Locator?

    /// Feature #85 WI-1: a CROSS-ENGINE restore position (an engine-neutral
    /// `Locator` from a just-departed legacy scroll host's handoff, or the disk
    /// legacy locator after a scroll session cleared the Readium envelope). It
    /// can't be a pre-mount `initialLocation` because converting its href needs
    /// the publication's reading order, available only post-open — so it is
    /// applied ONCE in the navigator's first `onLocationChange` (the navigator
    /// is attached there, so `navCommander.navigate` is valid). Nil for the
    /// normal same-engine envelope restore.
    @State var pendingCrossEngineRestore: Locator?

    /// Task 0152: the app-wide live level (notification, foreground, edge
    /// gesture). Read in `body`, so a change re-submits the text colour and
    /// pushes the link / image style without a reload.
    var screenBrightness: Double { ScreenBrightness.shared.level }

    /// WI-7 photo/custom-background compositing: tracks whether a decorative
    /// background image is stored for the current theme. Reloaded on appear and
    /// whenever the theme / custom-background toggle / revision changes (mirrors
    /// `ThemeBackgroundView`'s own reload triggers). Drives both the
    /// `ThemeBackgroundView` composition and the transparent-navigator decision.
    /// Non-`private` so the `+Background` extension's reload helper can write it.
    @State var hasBackgroundImage = false

    // MARK: - WI-10b TTS speaking-position follow (wiring in `+TTSFollow`)

    /// Per-spine offset table (offset→href+fraction); throttle cursor. See `+TTSFollow`.
    @State var ttsFollowMapper: ReadiumTTSFollowMapper?
    /// Task 0133: the read-aloud follow-along's state (queued offset, underline, Back).
    @State var ttsFollow = ReadAloudFollowState()

    // MARK: - Bug #299: bottom-chrome state

    /// Whole-book reading progress (0…1) for the scrubber thumb, updated from
    /// each Readium `locationDidChange` (`+BottomChrome`).
    @State var readingProgress: Double = 0
    /// Task 0078: page numbers for the scrubber / Go to page (nil until ready).
    @State var pageMap: ReaderPageMap?
    /// False until the first `locationDidChange`; the readouts say "Loading…" until then.
    @State var hasReadingLocation = false
    /// Task 0108: "2h 10m left" readout; nil while off or still learning the speed.
    @State var timeLeft: TimeLeftReadout?
    /// Keeps the target separate from the last navigator-reported position.
    /// A reference the host body never reads, so drag ticks skip the host.
    @State var progressSeek = ReaderProgressSeekModel()
    /// Resolves and submits the latest release. Teardown cancels the task.
    @State var progressSeekTask: Task<Void, Never>?

    // MARK: - Task 0023: translucent highlighter ink state

    @Environment(\.persistenceActor) var sharedInkPersistence
    @Environment(\.shpindexSync) var shpindexSync
    @State var flusherId = UUID()
    @State var inkSession: InkDrawingSession?
    /// Task 0026: page state + rendering inputs of the ink layer mounted
    /// inside the navigator view (it holds the rendered pagination maps).
    @State var inkLayer = InkPageLayerModel()
    @State var showUnanchoredInkSheet = false
    /// Task 0077: the last-page picture over the loading reader.
    @State var snapshotModel = OpenSnapshotModel()
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    /// A finger is drawing or erasing; hides the draw toolbar (task 0045).
    @State var isInkTouchActive = false
    /// Task 0016: teammate presence for this book.
    @State var teamPresence = TeamPresenceController()

    var body: some View {
        // WI-7: compose the decorative background BEHIND the navigator, mirroring
        // the legacy `ReaderContainerView` (`ZStack { if useCustomBackground {
        // ThemeBackgroundView }; reader }`). When transparency is active the
        // navigator renders clear-bodied over this layer. The compositing
        // wrapper + reload observers live in `ReadiumEPUBHost+Background` for the
        // 300-line budget.
        // Task 0042: the chrome and draw toolbar are drawn over the page.
        #if DEBUG
        let _ = ReaderScrubDragTrace.hostBodyEvaluated()
        #endif
        withPageMap(readerContent).overlay(alignment: .bottom) {
            bottomChromeOverlay
                .readerChromeVisible(isBottomChromeVisible)
        }
        .overlay(alignment: .bottom) {
            if isBottomChromeVisible {
                // The toolbar covers the page's bottom margin. Its outer gutters have no controls.
                HStack(spacing: 0) {
                    bottomChromeMarginGutter
                    Spacer(minLength: 0)
                    bottomChromeMarginGutter
                }
            }
        }
        .overlay(alignment: .bottom) {
            inkDrawToolbarOverlay
        }
        // WI-8 highlight observers, incl. the selection card overlay. Task 0010:
        // attached HERE so the card draws ABOVE the bottom chrome; attached to
        // `coreBody` it sat beneath the chrome, which covered (and ate taps
        // on) the card's Note / Read row.
        .modifier(highlightObservers)
        .modifier(TeamPresenceLifecycle(controller: teamPresence, fingerprint: fingerprint))
        // Task 0099: teammates' read-only annotations, in their own decoration group.
        .modifier(TeammateAnnotationsPainter(
            controller: teamPresence, bookKey: fingerprint.canonicalKey,
            isLowLight: settingsStore.theme.supportsLowLight
        ) { [highlightAdapter] set in
            highlightAdapter.setTeammateAnnotations(set.displays, me: set.me)
        })
        .onChange(of: isDrawModeActive) { _, active in
            if active {
                navCommander.clearSelection()
                inkSession?.beginDrawModeSession()
            } else {
                inkSession?.endDrawModeSession()
            }
        }
        .onChange(of: settingsStore.typography) { _, _ in
            invalidateRenderedInkPagination()
        }
        .task(id: shpindexSync?.inkRevision) {
            if (shpindexSync?.inkRevision ?? 0) > 0 {
                await reloadInkAnnotations()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .readerAnnotationsDidChange)) { _ in
            Task { @MainActor in
                await reloadInkAnnotations()
            }
        }
        // Task 0182: attach once the container's controller exists.
        .onChange(of: bookmarks.map(ObjectIdentifier.init), initial: true) { _, _ in
            guard let bookmarks, bookmarkToken == nil else { return }
            bookmarkToken = bookmarks.attach(bookmarkPage { [highlightAdapter] in highlightAdapter.spineHrefs })
        }
        .onDisappear {
            if let bookmarks, let bookmarkToken { bookmarks.detach(bookmarkToken) }
            bookmarkToken = nil
        }
    }

    private var readerContent: some View {
        ZStack {
            // The navigator and ink capture share one margin, so the ink
            // content box matches the text box.
            backgroundComposited(coreBody)
                // Before the padding, so the picture has the navigator's frame.
                .overlay { OpenSnapshotOverlay(model: snapshotModel, book: fingerprint.canonicalKey) }
                .padding(.bottom, ReaderMarginInfo.pageBottomMargin)
            inkOverlaySection
                .padding(.bottom, ReaderMarginInfo.pageBottomMargin)
            if isMarginInfoVisible {
                ReaderMarginInfoOverlay(
                    theme: settingsStore.theme, progress: readingProgress, hasLocation: hasReadingLocation,
                    showPercent: settingsStore.showMarginPercent,
                    showClock: settingsStore.showMarginClock)
                // Task 0152: the margin readout dims with the page.
                .lowLightDimmed(.multiply, isActive: settingsStore.theme.supportsLowLight)
                .transition(ReaderChromeTiming.transition)
            }
        }
        .overlay(alignment: .bottom) {
            if InkDrawModeGestureGate.allowsOverlayDismiss(
                isDrawModeActive: isDrawModeActive, isChromeVisible: isChromeVisible
            ), case .ready = viewModel?.state {
                ReaderMarginInfo.dismissTapStrip(onTap: dismissChromeFromMargin)
            }
        }
    }

    private var bottomChromeMarginGutter: some View {
        ReaderMarginInfo.dismissTapStrip(onTap: dismissChromeFromMargin)
            .frame(width: ReaderBottomChrome.toolbarHorizontalPadding)
    }

    private func dismissChromeFromMargin() {
        _ = ReaderTapZoneRouter.dismissVisibleChrome(
            isDrawModeActive: isDrawModeActive, isChromeVisible: isChromeVisible
        )
    }
}

#endif
