// Purpose: Navigation container that dispatches to format-specific reader views.
// Determines reader type from book format and provides shared chrome.
//
// Key decisions:
// - Dispatches to a format-specific reader host by `ReaderEngine.resolve(format:)`
//   — an internal per-format engine selector (feature #54). There is no
//   user-visible reading-mode toggle.
// - File URL resolved from fingerprintKey using the sandbox import convention.
// - DocumentFingerprint parsed from the canonical key string.
// - Format host views (TXTReaderHost, etc.) extracted to ReaderFormatHosts.swift (WI-004).
// - Annotations sheets: feature #62 split the unified panel into
//   `TOCSheet` (Contents/Bookmarks) + `HighlightsSheet` (review),
//   routed via `AnnotationsSheetRoute`.
// - Custom chrome overlay (ReaderTopChrome) replaces system nav bar for stable content layout.
// - TOC entries computed per format: EPUB from spine items, PDF from outline tree, TXT from Legado rules.
// - Search sheet wired with SearchService, SearchViewModel, and SearchView.
// - Book content is indexed for search on first open using format-specific extractors.
// - ThemeBackgroundView shown behind reader content when useCustomBackground is ON.
//
// @coordinates-with: ReaderTopChrome.swift, ReaderBottomChrome.swift, ReaderFormatHosts.swift,
//   TOCSheet.swift, HighlightsSheet.swift, AnnotationsSheetRoute.swift,
//   ReaderSettingsStore.swift, ReaderSettingsPanel.swift,
//   DocumentFingerprint.swift, SearchView.swift, ThemeBackgroundView.swift,
//   ReaderSearchCoordinator.swift,
//   ReaderUnifiedCoordinator.swift, ReaderTOCBuilder.swift

import SwiftUI
import SwiftData
import os

/// Container view that dispatches to the correct format-specific reader.
struct ReaderContainerView: View {

    let book: LibraryBookItem

    @Environment(\.dismiss) var dismiss
    @Environment(\.modelContext) var modelContext
    // `internal` (not `private`): the feature #101 WI-2b reading-time
    // mirror in `+Sheets.swift` fetches per-book stats through it.
    @Environment(\.persistenceActor) var persistenceActor
    @State var settingsStore = ReaderSettingsStore()
    @State var showSettings = false
    /// Feature #61 WI-3: whether the reader Book Details sheet is
    /// presented — driven by the More-menu's "Book details" row,
    /// replacing the feature-#60 WI-6c settings-panel interim.
    /// `internal` (not `private`) because the More-menu router and the
    /// `bookDetailsSheet` content both live in the `+Sheets.swift`
    /// extension — same reason as the sibling `showSettings` /
    /// `showShareSheet` flags.
    @State var showBookDetails = false
    /// Feature #101 WI-2b: the live session display for THIS book,
    /// mirrored off `.readerSessionTimeDidChange` (~1 post/min from the
    /// lifecycle helper) so Book details' "This session" row has the
    /// latest value the moment the sheet opens — the same mirror pattern
    /// as other reader events → chrome state. nil = no live
    /// session yet (the row shows "—").
    @State var currentSessionDisplay: String?
    /// Feature #101 WI-2b: the Reading time group's persisted inputs
    /// (per-book stats record + earliest session date), fetched when the
    /// Book details sheet presents. nil hides the section while in flight.
    @State var bookDetailsReadingStats: BookReadingTimeStats?
    /// Feature #61 WI-4: set by the Book Details "Export annotations…"
    /// row. The annotations panel and Book Details are sibling sheets
    /// on this view, so the panel is opened from Book Details'
    /// `.sheet(onDismiss:)` once it has fully dismissed — presenting
    /// both in one state update can drop the second sheet.
    @State var exportAnnotationsAfterBookDetailsDismiss = false
    /// Feature #62: `TOCSheet`'s Contents-empty "Open Search" CTA must
    /// open the reader search sheet — but `TOCSheet` is itself a sheet,
    /// so the search sheet is opened from `annotationsRoute`'s
    /// `.sheet(onDismiss:)` once `TOCSheet` has fully dismissed (the same
    /// sibling-sheet hand-off feature #61 established for Book Details).
    @State var openSearchAfterAnnotationsDismiss = false
    /// Feature #62: which annotations sheet the reader presents — `nil`
    /// when none is up. Replaces the feature-#60 WI-6b
    /// `showAnnotationsPanel` + `annotationsPanelInitialTab` pair: the
    /// `TOCSheet` and `HighlightsSheet` are mutually exclusive, so one
    /// optional route makes that a type invariant and carries the
    /// initial tab/filter inline. Kept `internal` (not `private`) so the
    /// More-menu router in `+Sheets.swift` can write it.
    @State var annotationsRoute: AnnotationsSheetRoute?
    @State var showSearch = false
    /// Feature #60 WI-6c: whether the reader More-menu popover is
    /// presented. The `⋯` button in `ReaderTopChrome` toggles it; the
    /// popover floats in the chrome overlay anchored to that button.
    @State var showMorePopover = false
    /// Feature #60 WI-6c: whether the system share sheet for the book
    /// file is presented — driven by the More-menu's "Share book" row.
    @State var showShareSheet = false
    @State private var showDictionary = false
    @State private var dictionaryWord: String = ""
    /// Controls whether the navigation bar chrome is visible. Tap content to toggle.
    @State private var isChromeVisible = true
    /// Task 0023: whether translucent highlighter ink draw mode is active.
    @State private var isDrawModeActive = false
    /// Computed TOC entries for the current book (format-specific).
    @State var tocEntries: [TOCEntry] = []
    /// Bug #313 r2: EPUB spine href order (empty for other formats) — feeds
    /// TOCSheet's preceding-entry fallback for entry-less spine items.
    @State var tocSpineHrefs: [String] = []
    /// Feature #62: true once the eager `ensureTOCReady()` build has
    /// completed. Passed into `TOCSheet` so its Contents tab does not
    /// flash a false "No table of contents" empty state when the
    /// Contents chrome button is tapped before the build resolves —
    /// the same load-vs-emptiness distinction `TOCSheet` already makes
    /// for bookmarks (`bookmarksDidLoad`).
    @State var tocDidLoad = false
    /// TTS service for read-aloud feature (WI-B03).
    @State var ttsService = TTSService()
    /// Current reading position for TOC scroll-to-current.
    @State var currentLocator: Locator?
    /// Whole-book plain text for read-aloud, loaded lazily on first speaker tap.
    @State var ttsLoadedText: String?

    // MARK: - Coordinators

    @State var searchCoordinator = ReaderSearchCoordinator()
    /// Feature #61 WI-4: drives the Book Details sheet's cover-replace
    /// PhotosPicker flow. Owned here (not inside `BookDetailsSheet`) so
    /// the pick survives the sheet's dismiss / re-present and its
    /// `coverVersion` bump re-renders the cover.
    @State var coverPickCoordinator = CoverPickCoordinator()

    /// Shared content cache — loads book text once, shared across search/TTS.
    @State var contentCache = BookContentCache()

    /// Bug #142: per-reader instance token. Generated once per
    /// ReaderContainerView mount and threaded into both EPUB and Foliate
    /// bridges so the DebugBridge registry can disambiguate same-book
    /// reopens (a late didFinish from an outgoing webview cannot match
    /// the new reader's token even if the fingerprintKey matches).
    /// Used by the DEBUG-only registry API; the field itself is plain
    /// state with no Release-build cost beyond a UUID.
    @State private var readerToken: UUID = UUID()

    /// Feature #57: handle to the live `FoliateSpikeView.Coordinator`
    /// for AZW3/MOBI books, populated by the spike's `makeCoordinator()`.
    /// The TTS path (`startTTS()`) calls the Coordinator's
    /// `extractPlainText()` through this box once the book has rendered.
    /// Holds the Coordinator `weak`, so this `@State` does not leak the
    /// reader. `internal` (not `private`) because `startAZW3TTS` lives
    /// in the `+Sheets.swift` extension — same reason as the sibling
    /// `showSettings` / `showShareSheet` flags.
    @State var foliateCoordinatorBox = FoliateCoordinatorBox()

    /// Feature #57 (round-2 Finding 1): the in-flight AZW3/MOBI
    /// extraction gate. The whole-book `extractPlainText()` section
    /// walk takes noticeable time; a rapid second speaker tap before
    /// it completes must not spawn a duplicate walk. `startAZW3TTS`
    /// stores its extraction `Task` here while it runs and clears it
    /// on completion; a re-tap with this non-nil is a no-op.
    /// `Task<String?, Never>` — `extractPlainText()` is non-throwing
    /// (its own 12 s timeout maps a hang to nil), so the gate always
    /// clears. `@State`-owned per-reader handle, never a global.
    /// `internal` for the `+Sheets.swift` extension (same reason as
    /// `foliateCoordinatorBox` above).
    @State var azw3ExtractionTask: Task<String?, Never>?

    #if DEBUG
    /// DebugBridge probe (feature #44). Registers on appear, unregisters on
    /// disappear. Holds a closure that the registry queries for the current
    /// position; v1 will wire per-format settle/eval hooks here.
    @State private var debugProbe: DebugReaderProbeAdapter?

    /// Bug #238 — in-flight bridge-search task. A new
    /// `.debugBridgeSearchCommand` URL cancels the previous task before
    /// spawning a new one; `.onDisappear` also cancels so a late completion
    /// can never fire `.readerNavigateToLocator` after the reader closes.
    /// `internal` (not `private`) for the +DebugBridgeSearch extension.
    @State var debugBridgeSearchTask: Task<Void, Never>?
    #endif

    var body: some View {
        ZStack {
            if settingsStore.useCustomBackground {
                ThemeBackgroundView(settingsStore: settingsStore)
            }

            Group {
                if let fingerprint = DocumentFingerprint(canonicalKey: book.fingerprintKey) {
                    // Route by ReaderEngine (feature #54). Tap handling lives
                    // in each UIKit bridge (UITapGestureRecognizer with
                    // shouldRecognizeSimultaneously). Do NOT add a SwiftUI
                    // overlay — it blocks scroll gestures. (bug #70)
                    engineReaderView(fingerprint: fingerprint)
                } else {
                    fingerprintErrorView
                }
            }

            // Custom chrome overlay — floats on top of content, never changes layout. (bug #62 v3)
            // Task 0011: fade in place at explicit zIndex above reader content so the
            // bar enters and exits in lockstep with `.statusBarHidden(!isChromeVisible)`.
            if isChromeVisible && !isDrawModeActive {
                readerChromeOverlay
                    .transition(ReaderChromeTiming.transition)
                    .zIndex(1)
            }

            // TTS control bar at the bottom (WI-B03)
            if ttsService.state != .idle {
                VStack {
                    Spacer()
                    TTSControlBar(
                        ttsService: ttsService,
                        settingsStore: settingsStore
                    )
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(2)
            }

            // Feature #60 WI-6c: the reader More-menu popover, anchored
            // to the `⋯` button in the top chrome. Floats above all
            // content + chrome; only present while the chrome is too,
            // so hiding the chrome dismisses it.
            if showMorePopover && isChromeVisible {
                readerMorePopoverOverlay
                    .transition(.opacity)
                    .zIndex(3)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .readerContentTapped)) { _ in
            // Task 0023: draw mode captures all page touches; never toggle chrome while drawing.
            guard InkDrawModeGestureGate.allowsChromeToggle(isDrawModeActive: isDrawModeActive) else {
                return
            }
            // A content tap toggles the chrome. If the More popover is
            // open, the tap should dismiss it rather than (also)
            // flipping the chrome out from under it.
            if showMorePopover {
                showMorePopover = false
            } else {
                toggleChrome()
            }
        }
        // Feature #60 WI-6b: the shared `ReaderBottomChrome` toolbar
        // posts these instead of threading handler closures through
        // every per-format host view. Contents/Notes open the
        // annotations panel on the matching tab; Display opens reader
        // settings. Bundled
        // into one modifier so `body` stays inside the type-checker's
        // complexity budget.
        .readerToolbarActionObservers(
            onContents: {
                // Feature #62: Contents opens `TOCSheet`; Notes opens
                // `HighlightsSheet` on the All filter — the design's
                // bottom-chrome routing.
                annotationsRoute = AnnotationsSheetRoute.route(forChromeButton: .contents)
            },
            onNotes: {
                annotationsRoute = AnnotationsSheetRoute.route(forChromeButton: .notes)
            },
            onDisplay: { showSettings = true },
            onDraw: supportsInkDrawing ? { toggleDrawMode() } : nil
        )
        // Feature #60 WI-6c: the More-menu popover posts the five
        // `.readerMore*` notifications; each maps 1:1 from a
        // `ReaderMoreMenuRow`. Bundled into one modifier so `body`
        // stays inside the type-checker's complexity budget (same
        // reason as the WI-6b toolbar observers above). Action
        // semantics live in `handleMoreMenuAction(_:)`.
        .readerMoreMenuActionObservers { row in
            handleMoreMenuAction(row)
        }
        // Page turn from tap zones — handled by unified renderer directly.
        // Native mode bridges handle taps internally (center=chrome toggle).
        // Left/right zones only functional in unified paged mode. (bug #81)
        .accessibilityAction(named: isChromeVisible ? "Hide toolbar" : "Show toolbar") {
            toggleChrome()
        }
        .toolbar(.hidden, for: .navigationBar)
        .statusBarHidden(!isChromeVisible)
        // Feature #60 WI-10: tint the status bar to match the reader
        // theme. `preferredColorScheme` resolves to `.dark` for the
        // dark-family themes (Dark / OLED / Photo) so the status-bar
        // text stays light-on-dark, and `.light` for Paper / Sepia so
        // it stays dark-on-light. WI-11 migrated `theme` to
        // `ReaderThemeV2`, so the token is read directly.
        .preferredColorScheme(settingsStore.theme.preferredColorScheme)
        .ignoresSafeArea(edges: .top)
        .onReceive(NotificationCenter.default.publisher(for: .readerDefineRequested)) { notification in
            guard let info = notification.object as? TextSelectionInfo else { return }
            if let word = DictionaryLookup.extractWord(from: info.selectedText) {
                dictionaryWord = word
                showDictionary = true
            }
        }
        .modifier(ReaderReadAloudObserver(
            speakSelection: { ttsService.startSpeaking(text: $0, fromOffset: 0) }
        ))
        .sheet(isPresented: $showDictionary) {
            DictionarySheet(word: dictionaryWord)
        }
        // Bug #262 / GH #1136: the live AZW3/MOBI Contents source. Folded
        // into a dedicated `ViewModifier` (not an inline `.onReceive`)
        // because the body expression is already at SwiftUI's type-inference
        // ceiling — an inline observer trips "unable to type-check in
        // reasonable time".
        .modifier(FoliateTOCAvailableObserver(
            bookFingerprintKey: book.fingerprintKey,
            onEntries: { entries in
                tocEntries = entries
                tocDidLoad = true
            }
        ))
        .onReceive(NotificationCenter.default.publisher(for: .readerPositionDidChange)) { notification in
            guard let locator = notification.object as? Locator else { return }
            currentLocator = locator
            #if DEBUG
            // Bug #257: surface the live reading position into the DebugBridge
            // probe so `snapshot.position` reflects where the reader actually
            // is — including after an `open?position=N` seek. The string shape
            // mirrors the `open?position=` URL grammar per format so a
            // round-trip (seek then snapshot) is symmetric for TXT / MD.
            debugProbe?.livePositionString = Self.debugPositionString(for: locator)
            #endif
        }
        #if DEBUG
        // Bug #144: pull bridge-driven theme changes into the live store.
        // `RealDebugBridgeContext.theme(_:_:)` writes UserDefaults via a
        // short-lived `ReaderSettingsStore`; this observer mirrors the
        // change into the @State-owned store so an open reader re-themes
        // without an app relaunch.
        //
        // Bug #145: respect per-book override semantics. The bridge
        // command writes the GLOBAL default. When the active book has
        // a per-book override that explicitly sets a field
        // (`themeName != nil` / `fontSize != nil`), per-book wins for
        // that field — skip applying the bridge's value to keep
        // session state consistent with what reopen would re-apply.
        // Fields the per-book override leaves nil still inherit from
        // global, so the bridge change does take effect there.
        .onReceive(NotificationCenter.default.publisher(for: .debugBridgeThemeChanged)) { notification in
            guard let userInfo = notification.userInfo else { return }
            let perBook = PerBookSettingsStore.settings(
                for: book.fingerprintKey,
                baseURL: Self.perBookSettingsBaseURL
            )
            // Theme: skip when per-book themeName is explicitly set.
            // Feature #60 WI-11: decode the bridge's `mode` string via
            // `ReaderThemeV2(recognized:)` — it accepts both the new
            // rawValues the bridge now posts (`paper` / `dark`) and a
            // legacy `light` from any older notification, and yields
            // nil for an unrecognized string (no clobber).
            if perBook?.themeName == nil,
               let modeRaw = userInfo["mode"] as? String,
               let theme = ReaderThemeV2(recognized: modeRaw),
               settingsStore.theme != theme {
                settingsStore.theme = theme
            }
            // Font size: skip when per-book fontSize is explicitly set.
            if perBook?.fontSize == nil,
               let fontSize = userInfo["fontSize"] as? Int {
                var typography = settingsStore.typography
                let newSize = Double(fontSize)
                if typography.fontSize != newSize {
                    typography.fontSize = newSize
                    settingsStore.typography = typography
                }
            }
        }
        // Feature #45 WI-4c-b: drive TTS from outside the play-button tap.
        // XCUITest's gesture path cannot reliably activate AVSpeechSynthesizer's
        // audio session under iOS 26.5, so verification tests fire
        // `vreader-debug://tts?action=start` after opening a book.
        // Reuses startTTS() so the audio-session activation path is identical
        // to a real user tap — that's the property we need spike-0 to verify.
        .onReceive(NotificationCenter.default.publisher(for: .debugBridgeTTSCommand)) { notification in
            guard let action = notification.userInfo?["action"] as? String else { return }
            switch action {
            case "start":
                if ttsService.state == .idle {
                    startTTS()
                }
            case "stop":
                if ttsService.state != .idle {
                    ttsService.stop()
                }
            default:
                break
            }
        }
        // Bug #238 — drive the in-reader search sheet from outside the
        // chrome. Factored into a dedicated `ViewModifier` (same precedent
        // as `ReaderReadAloudObserver`) so adding the new observer
        // doesn't push `body` over SwiftUI's type-inference budget.
        .modifier(ReaderDebugBridgeSearchObserver(
            onCommand: { query, index in
                handleDebugBridgeSearchCommand(query: query, index: index)
            }
        ))
        // Bug #253 — present a reader sheet from outside the chrome so the
        // sheet's rendered content becomes CU-free verifiable via `snapshot`
        // + `eval`. Factored into a dedicated `ViewModifier` (same precedent
        // as the search observer above) so adding it doesn't push `body` over
        // SwiftUI's type-inference budget. The handler sets the SAME `@State`
        // / `annotationsRoute` the chrome buttons set — no parallel logic.
        .modifier(ReaderDebugBridgePresentObserver(
            onCommand: { sheet, tab, detent in
                handleDebugBridgePresentSheet(sheet: sheet, tab: tab, detent: detent)
            }
        ))
        // Bug #1218 — surface the active TXT reader's rendered (post-Simp→Trad)
        // text into the DebugBridge probe so the `txt-content` command can read
        // it CU-free. iOS 26 SwiftUI flattens the chunked TXT reader's inner
        // cells into the container, whose accessibility VALUE is the
        // load-bearing `restoredOffset:…` state probe, so XCUITest cannot read
        // the rendered content directly. `TXTReaderContainerView` posts the
        // converted display text on `.debugBridgeRenderedTextChanged`; this
        // observer writes it onto the SAME `debugProbe` instance registered in
        // `.onAppear` (mirrors the bug #257 `livePositionString` wiring), gated
        // on a matching `fingerprintKey` (guards a stale post from an outgoing
        // reader). Factored into a dedicated `ViewModifier` (same precedent as
        // the search / present observers above) so it doesn't push `body` over
        // SwiftUI's type-inference budget. Only meaningful for TXT; harmless
        // for other formats (they never post it).
        .modifier(ReaderDebugBridgeRenderedTextObserver(
            onText: { fingerprintKey, text in
                guard fingerprintKey == book.fingerprintKey else { return }
                debugProbe?.renderedText = text
            }
        ))
        // Feature #74 — surface the active TXT/MD reader's persisted locate-bloom
        // counters into the DebugBridge probe so a post-settle `snapshot` proves
        // the bloom fired (the ~1.5s sub-second visual can't be screenshot /
        // video-captured on the Screen-Sharing virtual display).
        // `HighlightableTextView` posts `(count, peakIntensity)` on each play +
        // tick; this caches the latest tuple onto the active probe's
        // `landingBloomProbe` closure (which the snapshot reads). Same dedicated-
        // ViewModifier precedent as the rendered-text observer above so it
        // doesn't push `body` over SwiftUI's type-inference budget.
        .modifier(ReaderDebugBridgeLandingBloomObserver(
            onBloom: { count, peakIntensity in
                debugProbe?.landingBloomProbe = { (count: count, peakIntensity: peakIntensity) }
            }
        ))
        // Bug #237 — DebugBridge highlight-driver observer lives in the
        // TXT and MD format hosts, NOT here. Format hosts have the source
        // text + chapter index they need to build canonical Locators via
        // `LocatorFactory`, and they own a `HighlightCoordinator`. Wiring
        // the observer here would mean any EPUB/PDF/AZW3 reader receiving
        // a stray `vreader-debug://highlight` URL would persist a
        // TXT-shaped highlight against its own book — invisible because
        // EPUB/PDF require an anchor, and a dedupe mismatch (canonicalHash
        // includes textQuote/context). See TXTReaderContainerView and
        // MDReaderContainerView for the per-format observer wiring.
        #endif
        // PERF: Single deferred .task for all non-critical setup.
        // Per-book settings + TOC prep deferred to avoid contending with the
        // format host's file-open .task.
        .task {
            // Per-book settings (bug #84) — fast file read, do first
            let perBook = PerBookSettingsStore.settings(
                for: book.fingerprintKey,
                baseURL: Self.perBookSettingsBaseURL
            )
            if perBook != nil {
                let resolved = PerBookSettingsStore.resolve(
                    perBook: perBook, global: settingsStore
                )
                settingsStore.applyResolvedSettings(resolved)
            }
            // Feature #62: build the TOC eagerly on reader load — for
            // TXT it feeds the chapter progress bar (bug #31), and for
            // every format it gets `tocEntries` populated before the
            // user can reach the Contents chrome button. The eager
            // build alone is best-effort (the build is async); the
            // hard guarantee that `TOCSheet`'s "No table of contents"
            // empty state means "this book ships no TOC" rather than
            // "still loading" is the `tocDidLoad` flag passed into the
            // sheet — it withholds the empty state until the build
            // resolves. `ensureTOCReady()` is idempotent.
            ensureTOCReady()
            // Bug #79 (REOPENED): eagerly prepare the search pipeline on reader
            // open so the FIRST search of a session shows the real search field
            // immediately instead of the "Preparing search…" placeholder. The
            // eager call was removed in fd12ab0e because the cold SQLite open
            // ran on the MainActor (bug #89 stall); `prepareEagerly` now builds
            // the store OFF the MainActor, so reader open is not blocked.
            if let fp = DocumentFingerprint(canonicalKey: book.fingerprintKey) {
                await searchCoordinator.prepareEagerly(fingerprint: fp)
            }
        }
        .sheet(isPresented: $showSettings) {
            ReaderSettingsPanel(
                store: settingsStore,
                bookFingerprintKey: book.fingerprintKey,
                perBookBaseURL: Self.perBookSettingsBaseURL,
                formatCapabilities: BookFormat(rawValue: book.format.lowercased())?.capabilities,
                bookFormat: BookFormat(rawValue: book.format.lowercased())
            )
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        }
        // Feature #62: the annotations panel split — Contents/Bookmarks
        // present `TOCSheet`, the review filters present `HighlightsSheet`.
        // One `.sheet(item:)` over the `AnnotationsSheetRoute` replaces the
        // legacy `.sheet(isPresented:)` over the unified `AnnotationsPanelView`.
        .sheet(item: $annotationsRoute, onDismiss: {
            // The TOCSheet "Open Search" CTA defers the search sheet to
            // this dismiss handler — TOCSheet is itself a sheet, so
            // presenting `showSearch` while it is up risks the
            // double-sheet drop (the feature-#61 sibling-sheet pattern).
            if openSearchAfterAnnotationsDismiss {
                openSearchAfterAnnotationsDismiss = false
                showSearch = true
            }
        }) { route in
            annotationsSheet(for: route)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSearch) {
            searchSheet
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        // Feature #60 WI-6c: the More-menu "Share book" row presents
        // the system share sheet for the book file. Reuses the
        // library's `ShareSheet` (book-file `UIActivityViewController`).
        .sheet(isPresented: $showShareSheet) {
            ShareSheet(book: book)
        }
        // Feature #61 WI-3: the More-menu "Book details" row presents
        // the reader Book Details sheet. Content composed in
        // `bookDetailsSheet` (ReaderContainerView+Sheets.swift) so the
        // body stays inside the type-checker's complexity budget.
        .sheet(isPresented: $showBookDetails, onDismiss: {
            // Feature #61 WI-4 / #62: the "Export annotations…" row
            // routes to `HighlightsSheet` (Highlights filter) — opened
            // here, after Book Details has fully dismissed, because the
            // two are sibling sheets sharing this view's presenter.
            if exportAnnotationsAfterBookDetailsDismiss {
                exportAnnotationsAfterBookDetailsDismiss = false
                annotationsRoute = .highlights(initialFilter: .highlights)
            }
        }) {
            // Design `vreader-book-details.jsx` sizes the stacked sheet
            // at 660pt — a tall partial sheet, not full-height; `.large`
            // is offered so the user can expand it.
            bookDetailsSheet
                .presentationDetents([.height(660), .large])
                .presentationDragIndicator(.visible)
        }
        // Feature #101 WI-2b: mirror the live session display + fetch the
        // Reading time stats when Book details presents. Bundled into one
        // modifier (ReaderContainerView+Sheets) — this body is near the
        // type-checker's expression-complexity ceiling.
        .modifier(bookDetailsReadingTimeMirror)
        // Search setup deferred until search sheet opens (bug #64)
        .onChange(of: showSearch) { _, isShowing in
            if isShowing { ensureSearchReady() }
        }
        // Feature #62: the bug-#64 `.onChange(of: showAnnotationsPanel)`
        // deferred-TOC call is dropped — `ensureTOCReady()` is now an
        // eager preload in the reader-load `.task` above, so the TOC is
        // ready before the Contents chrome button is reachable.
        // Feature #57: cancel an in-flight AZW3/MOBI TTS extraction
        // walk when the reader is dismissed, so a late completion can
        // never call `startSpeaking` after the reader has closed. The
        // post-await block in `startAZW3TTS` also re-checks
        // `Task.isCancelled`, so cancellation here suppresses late
        // speech even if the walk had already resolved.
        // Bug #238 (DEBUG-only): same posture for the bridge-search
        // task — kill it so a late result tap can never post
        // `.readerNavigateToLocator` after the reader closes.
        .onDisappear {
            azw3ExtractionTask?.cancel()
            azw3ExtractionTask = nil
            #if DEBUG
            debugBridgeSearchTask?.cancel()
            debugBridgeSearchTask = nil
            #endif
        }
        #if DEBUG
        .onAppear {
            installDebugReaderProbe()
        }
        .onDisappear {
            if let probe = debugProbe {
                DebugReaderRegistry.shared.unregister(probe)
                debugProbe = nil
            }
        }
        #endif
    }

    #if DEBUG
    /// Builds and registers the DEBUG reader probe. Extracted from the
    /// `.onAppear` closure in the view body so the body expression stays
    /// within the Swift type-checker budget (Xcode 27.2 failed with
    /// "unable to type-check this expression in reasonable time").
    private func installDebugReaderProbe() {
        let probe = DebugReaderProbeAdapter(
            fingerprintKey: book.fingerprintKey,
            format: book.format
            // positionProvider intentionally defaults to nil-returning
            // — wiring currentLocator → string lands when DebugSnapshot
            // reads from the registry (next WI). Returning a stand-in
            // value here would mislead consumers into treating it as
            // a real position.
        )
        // Bug #126: wire jsEvaluator for EPUB. Closure captures the
        // book's fingerprintKey and pulls the registry's keyed webview
        // ref at call-time. The registry's `epubWebView(for:)` returns
        // nil if the stored webview was registered for a different
        // book — preventing a late didFinish from an outgoing reader
        // from being matched against an incoming probe (Codex audit
        // 2026-05-06). Compare on the typed enum, not raw string, so
        // case/aliasing drift can't silently disable the wiring.
        if resolvedFingerprintFormat == .epub {
            let key = book.fingerprintKey
            let token = readerToken
            // Feature #42 WI-5: when the Readium engine is active, route
            // eval to the Readium navigator's `evaluateJavaScriptValue`
            // (which already JSON-serializes the `Result<Any, Error>` per
            // the WI-4 `ReadiumNavigatorEvaluating` seam) instead of the
            // legacy keyed `epubWebView`. Selected on the same flag the
            // dispatcher routes on, so eval reaches whichever engine is
            // actually rendering this book.
            probe.jsEvaluator = { @MainActor script in
                // Evaluate the flag routing LIVE at call time so eval reaches
                // whichever engine is actually rendering.
                if Self.epubEvalUsesReadiumEngine() {
                    guard let navigator = DebugReaderRegistry.shared.readiumNavigator(for: key, token: token) else {
                        throw DebugReaderProbeError.evalUnsupported(format: "epub")
                    }
                    return try await navigator.evaluateJavaScriptValue(script)
                }
                guard let webView = DebugReaderRegistry.shared.epubWebView(for: key, token: token) else {
                    throw DebugReaderProbeError.evalUnsupported(format: "epub")
                }
                let raw = try await webView.evaluateJavaScript(script)
                let normalized: Any = raw ?? NSNull()
                return try JSONSerialization.data(
                    withJSONObject: normalized,
                    options: [.fragmentsAllowed]
                )
            }
            // Bug #141: wire settleStrategy for EPUB. The registry's
            // `awaitReaderSettled` fast-paths if the WKWebView already
            // fired `didFinish` (page-load complete), else suspends
            // until it does or the timeout throws `settleTimeout` —
            // replacing the 100ms placeholder for native EPUB.
            probe.settleStrategy = { @MainActor timeout in
                try await DebugReaderRegistry.shared.awaitReaderSettled(
                    for: key, token: token, timeout: timeout
                )
            }
        } else if resolvedFingerprintFormat == .azw3 {
            // BookFormat.azw3 covers all Foliate-rendered formats
            // (azw3/azw/mobi/prc per FormatCapabilities); the
            // FoliateViewBridge is the single host for all of them.
            // Bug #141: wire jsEvaluator for AZW3/MOBI via the same
            // keyed-binding pattern as the bug #126 EPUB fix. Foliate
            // hosts a separate WKWebView (FoliateViewBridge) registered
            // via `setActiveFoliateWebView(_:for:)` from the
            // FoliateViewCoordinator's didFinish.
            let key = book.fingerprintKey
            let token = readerToken
            let formatString = book.format
            probe.jsEvaluator = { @MainActor script in
                guard let webView = DebugReaderRegistry.shared.foliateWebView(for: key, token: token) else {
                    throw DebugReaderProbeError.evalUnsupported(format: formatString)
                }
                let raw = try await webView.evaluateJavaScript(script)
                let normalized: Any = raw ?? NSNull()
                return try JSONSerialization.data(
                    withJSONObject: normalized,
                    options: [.fragmentsAllowed]
                )
            }
            // Bug #141: wire settleStrategy for AZW3/MOBI. Foliate-js
            // fires `relocate` only after the book is paginated and
            // rendered; `FoliateSpikeView.Coordinator` marks the
            // reader settled from its `relocate` handler. The registry
            // fast-paths if that already fired, else suspends until it
            // does or the timeout throws `settleTimeout` — replacing
            // the 100ms placeholder for the Foliate path.
            probe.settleStrategy = { @MainActor timeout in
                try await DebugReaderRegistry.shared.awaitReaderSettled(
                    for: key, token: token, timeout: timeout
                )
            }
        }
        // TXT/MD/PDF intentionally leave `settleStrategy` nil — the
        // 100ms `Task.sleep` fallback in `DebugReaderProbeAdapter`
        // stays for those formats (out of scope for bug #141).
        // Feature #45 WI-4c-c: surface TTS state into DebugSnapshot.
        // Closure captures the @MainActor @Observable TTSService owned
        // by this view; runs @MainActor whenever the snapshot path
        // reads `probe.currentTTSState` / `currentTTSOffsetUTF16`.
        // Offset is meaningless while idle (TTSService resets it to
        // 0 on stop), so we map idle → nil for offset to signal
        // "no current reading position" to consumers.
        let service = ttsService
        probe.ttsProbe = { @MainActor in
            let state = service.state
            let offset: Int? = (state == .idle) ? nil : service.currentOffsetUTF16
            return (state: state.publicName, offsetUTF16: offset)
        }
        debugProbe = probe
        // Bug #142: tell the registry the expected token BEFORE
        // registering the probe — that way, if a coordinator's
        // didFinish from an outgoing reader fires concurrently, the
        // registry can reject the stale write rather than clobber
        // the new reader's binding.
        DebugReaderRegistry.shared.setExpectedReaderToken(readerToken)
        DebugReaderRegistry.shared.register(probe)
    }
    #endif

    // MARK: - Resolved Helpers

    /// The resolved book format enum value.
    var resolvedBookFormat: BookFormat {
        BookFormat(rawValue: book.format.lowercased()) ?? .txt
    }

    /// Feature #42 WI-5 (Codex Med-3): the canonical book format parsed from
    /// `book.fingerprintKey` (the structural primary key), falling back to the
    /// `book.format` String column only when the key is unparseable. The DEBUG
    /// eval-gate routes on THIS, not `resolvedBookFormat` — bug #246 / GH #1072
    /// hardened `engineReaderView` to dispatch on `fingerprint.format`, and the
    /// eval wiring must agree, or a stale `book.format` column (a SwiftData
    /// migration / restore edit that updated one column but not the other)
    /// could wire the wrong engine's eval bridge while the reader renders the
    /// engine the fingerprint dictates.
    var resolvedFingerprintFormat: BookFormat {
        DocumentFingerprint(canonicalKey: book.fingerprintKey)?.format ?? resolvedBookFormat
    }

    // MARK: - Chrome Toggle (bug #62 v3)

    /// Toggles chrome overlay visibility. Content is pixel-stable because we use
    /// a custom overlay (ReaderTopChrome) instead of the system nav bar.
    ///
    /// Feature #60 WI-6c: hiding the chrome also clears `showMorePopover`.
    /// The popover only renders while the chrome does, so without this
    /// a chrome-hide that bypasses the content-tap path (e.g. the
    /// "Hide toolbar" accessibility action) would leave `showMorePopover`
    /// set and resurrect the popover when the chrome reappears.
    private func toggleChrome() {
        withAnimation(ReaderChromeTiming.animation) {
            isChromeVisible.toggle()
            if !isChromeVisible {
                showMorePopover = false
            }
        }
    }

    /// Task 0023 (finding #9): ink drawing is only supported by the Readium EPUB engine.
    nonisolated static func supportsInkDrawing(
        format: BookFormat,
        readiumFlagEnabled: Bool
    ) -> Bool {
        let engine = ReaderEngine.resolve(format: format)
        if engine == .epubReadium {
            return true
        }
        if engine == .epubWKWebView {
            return ReaderEngine.routeEPUB(readiumFlagEnabled: readiumFlagEnabled) == .epubReadium
        }
        return false
    }

    /// Whether the currently open book's reader engine supports ink drawing.
    var supportsInkDrawing: Bool {
        Self.supportsInkDrawing(
            format: resolvedFingerprintFormat,
            readiumFlagEnabled: FeatureFlags.shared.isEnabled(.readiumEPUBEngine)
        )
    }

    /// Task 0023: entering draw mode dismisses settings/chrome overlays so the
    /// page stays unobstructed; exiting restores normal reader interaction.
    /// No-ops on engines that do not mount the ink drawing toolbar/overlay.
    private func toggleDrawMode() {
        guard supportsInkDrawing else {
            isDrawModeActive = false
            return
        }
        withAnimation(ReaderChromeTiming.animation) {
            isDrawModeActive.toggle()
            if isDrawModeActive {
                isChromeVisible = false
                showMorePopover = false
                showSettings = false
            }
        }
    }

    // MARK: - File URL Resolution

    /// Resolves the sandbox file URL using the same convention as BookImporter.
    var resolvedFileURL: URL {
        let booksDir = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ImportedBooks", isDirectory: true)
        let safeName = book.fingerprintKey.replacingOccurrences(of: ":", with: "_")
        let bookFormat = BookFormat(rawValue: book.format.lowercased())
        let ext = bookFormat?.fileExtensions.first ?? book.format.lowercased()
        return booksDir
            .appendingPathComponent(safeName)
            .appendingPathExtension(ext)
    }

    // MARK: - Per-Book Settings Base URL (A05)

    /// Directory where per-book settings JSON files are stored.
    static let perBookSettingsBaseURL: URL = {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PerBookSettings", isDirectory: true)
    }()

    // MARK: - Device ID

    /// Stable device identifier for reading position and session tracking.
    static let deviceId: String = {
        #if canImport(UIKit)
        return UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
        #else
        return UUID().uuidString
        #endif
    }()

    // MARK: - Engine Dispatch

    /// Dispatches to the format-specific reader host, selecting the host by
    /// `ReaderEngine.resolve(format:)` (feature #54).
    ///
    /// Bug #246 / GH #1072: the dispatch reads `fingerprint.format` — the
    /// canonical `BookFormat` already parsed from `book.fingerprintKey` by
    /// the `body`'s `DocumentFingerprint(canonicalKey:)` guard — instead of
    /// re-deriving the format from `book.format` (the parallel String
    /// `@Model` column). `book.format` is set once at `Book.init` from
    /// `fingerprint.format.rawValue` and never re-synced, so a SwiftData
    /// migration / restore-path edit / direct-write that changes one
    /// without the other can leave the column stale while the canonical
    /// fingerprint key stays correct. Routing off the canonical key
    /// (the structural primary key) makes the dispatch drift-proof
    /// without depending on every future writer to keep the two in sync.
    /// Note: the `unsupportedFormatView` helper is retained for future
    /// surfaces and pinned by `ReaderContainerViewEngineDispatchTests`;
    /// `fingerprint.format` is already a typed `BookFormat` so this
    /// dispatch reaches every case unconditionally.
    /// Whether EPUB eval should target the Readium navigator vs the legacy keyed
    /// WebView, by the SAME flag decision the dispatcher uses. Extracted so the
    /// type-heavy DebugBridge-probe setup function stays inside the compiler's
    /// type-check budget.
    static func epubEvalUsesReadiumEngine() -> Bool {
        ReaderEngine.routeEPUB(
            readiumFlagEnabled: FeatureFlags.shared.isEnabled(.readiumEPUBEngine)
        ) == .epubReadium
    }

    @ViewBuilder
    func engineReaderView(fingerprint: DocumentFingerprint) -> some View {
        switch ReaderEngine.resolve(format: fingerprint.format) {
        case .epubWKWebView:
            // Feature #42: route EPUB to the Readium engine when the
            // `readiumEPUBEngine` flag is ON (default ON since the WI-14 G2 flip
            // 2026-06-01 → Readium is the default; a persisted override OFF
            // reverts to `EPUBReaderHost`). The flag read lives here in the
            // dispatcher, not in the pure `ReaderEngine.resolve`. `if`/`else`
            // (not an inner `switch`) so the EPUB dispatch keeps a single
            // `case` label — the source-level dispatch guard slices on case
            // boundaries.
            if ReaderEngine.routeEPUB(
                readiumFlagEnabled: FeatureFlags.shared.isEnabled(.readiumEPUBEngine)
            ) == .epubReadium {
                ReadiumEPUBHost(
                    fileURL: resolvedFileURL,
                    fingerprint: fingerprint,
                    modelContainer: modelContext.container,
                    settingsStore: settingsStore,
                    readerToken: readerToken,
                    ttsService: ttsService,
                    isChromeVisible: isChromeVisible,
                    progressChapterTitle: epubProgressChapterTitle,
                    isDrawModeActive: isDrawModeActive,
                    onExitDrawMode: {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isDrawModeActive = false
                        }
                    }
                )
            } else {
                EPUBReaderHost(
                    fileURL: resolvedFileURL,
                    fingerprint: fingerprint,
                    modelContainer: modelContext.container,
                    settingsStore: settingsStore,
                    ttsService: ttsService,
                    readerToken: readerToken,
                    progressChapterTitle: epubProgressChapterTitle
                )
            }
        case .epubReadium:
            // `resolve(format:)` never returns this (the Readium choice is made
            // by `routeEPUB` above); handled for switch totality.
            ReadiumEPUBHost(
                fileURL: resolvedFileURL,
                fingerprint: fingerprint,
                modelContainer: modelContext.container,
                settingsStore: settingsStore,
                readerToken: readerToken,
                ttsService: ttsService,
                isChromeVisible: isChromeVisible,
                progressChapterTitle: epubProgressChapterTitle,
                isDrawModeActive: isDrawModeActive,
                onExitDrawMode: {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isDrawModeActive = false
                    }
                }
            )
        case .pdfKit:
            PDFReaderHost(
                fileURL: resolvedFileURL,
                fingerprint: fingerprint,
                modelContainer: modelContext.container,
                ttsService: ttsService,
                settingsStore: settingsStore
            )
        case .textNative:
            TXTReaderHost(
                fileURL: resolvedFileURL,
                fingerprint: fingerprint,
                modelContainer: modelContext.container,
                settingsStore: settingsStore,
                ttsService: ttsService,
                tocEntries: tocEntries
            )
        case .markdownNative:
            MDReaderHost(
                fileURL: resolvedFileURL,
                fingerprint: fingerprint,
                modelContainer: modelContext.container,
                settingsStore: settingsStore,
                ttsService: ttsService
            )
        case .foliateWeb:
            // Wraps the live AZW3/MOBI spike. Bug #260: `ttsService` is
            // threaded so the bottom chrome hides while TTS plays
            // (it would otherwise stack over the TTS control bar).
            FoliateContainerView(
                bookURL: resolvedFileURL,
                fingerprintKey: book.fingerprintKey,
                readerToken: readerToken,
                settingsStore: settingsStore,
                coordinatorBox: foliateCoordinatorBox,
                ttsService: ttsService
            )
        }
    }

    // MARK: - Error / Unsupported Views

    /// Shown when the book's `fingerprintKey` cannot be parsed into a
    /// `DocumentFingerprint`.
    var fingerprintErrorView: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("Unable to open this book.")
                .font(.title3)
                .foregroundStyle(.secondary)
        }
        .accessibilityIdentifier("fingerprintErrorView")
    }

    /// Shown when the book's format string maps to no known `BookFormat`.
    func unsupportedFormatView(format: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.questionmark")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("\(format) reader coming soon")
                .font(.title3)
                .foregroundStyle(.secondary)
        }
        .accessibilityIdentifier("unsupportedFormatView")
    }
}

/// Dedicated `ViewModifier` for the selection-popover "Read"
/// (`.readerReadAloudRequested`) action. Factored out of
/// `ReaderContainerView.body` so the body stays under SwiftUI's
/// type-inference budget. "Read" speaks the selection via TTS (preempts the
/// book session, no resume).
private struct ReaderReadAloudObserver: ViewModifier {
    let speakSelection: (String) -> Void

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .readerReadAloudRequested)) { notification in
                guard let info = notification.object as? TextSelectionInfo else { return }
                let text = info.selectedText
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                speakSelection(text)
            }
    }
}
