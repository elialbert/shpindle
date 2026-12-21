// Purpose: Navigation container that dispatches to format-specific reader views.
// Determines reader type from book format and provides shared chrome.
//
// Key decisions:
// - Dispatches to a format-specific reader host by `ReaderEngine.resolve(format:)`
//   — an internal per-format engine selector (feature #54). There is no
//   user-visible reading-mode toggle.
// - File URL resolved from fingerprintKey using the sandbox import convention.
// - DocumentFingerprint parsed from the canonical key string.
// - Format host views (PDFReaderHost, etc.) extracted to ReaderFormatHosts.swift (WI-004).
// - Annotations sheets: feature #62 split the unified panel into
//   `TOCSheet` (Contents/Bookmarks) + `HighlightsSheet` (review),
//   routed via `AnnotationsSheetRoute`.
// - Custom chrome overlay (ReaderTopChrome) replaces system nav bar for stable content layout.
// - TOC entries computed per format: EPUB from spine items, PDF from outline tree.
// - Search sheet wired with SearchService, SearchViewModel, and SearchView.
// - Book content is indexed for search on first open using format-specific extractors.
// - ThemeBackgroundView shown behind reader content when useCustomBackground is ON.
//
// @coordinates-with: ReaderTopChrome.swift, ReaderBottomChrome.swift, ReaderFormatHosts.swift,
//   TOCSheet.swift, HighlightsSheet.swift, AnnotationsSheetRoute.swift,
//   ReaderSettingsStore.swift, ReaderSettingsPanel.swift,
//   DocumentFingerprint.swift, SearchView.swift, ThemeBackgroundView.swift,
//   ReaderSearchCoordinator.swift,
//   ReaderTOCBuilder.swift

import SwiftUI
import UIKit
import SwiftData
import os

/// Container view that dispatches to the correct format-specific reader.
struct ReaderContainerView: View {

    let book: LibraryBookItem

    @Environment(\.dismiss) var dismiss
    @Environment(\.modelContext) var modelContext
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
    /// Task 0078: the open book's page map, published by the format host.
    @State var pageMap: ReaderPageMap?
    /// Feature #60 WI-6c: whether the reader More-menu popover is
    /// presented. The `⋯` button in `ReaderTopChrome` toggles it; the
    /// popover floats in the chrome overlay anchored to that button.
    @State var showMorePopover = false
    /// Task 0190: the "Report a problem" sheet, when open.
    @State var reportModel: ReportProblemModel?
    /// Feature #60 WI-6c: whether the system share sheet for the book
    /// file is presented — driven by the More-menu's "Share book" row.
    @State var showShareSheet = false
    /// Controls whether the navigation bar chrome is visible. Books open with it
    /// hidden (task 0045); tap content to toggle.
    @State private var isChromeVisible = false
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
    /// The pending read-aloud start (text still loading); cancelled on close (0232).
    @State var ttsStartTask: Task<Void, Never>?
    /// Current reading position for TOC scroll-to-current.
    @State var currentLocator: Locator?
    /// Task 0223: the chapter fraction on screen (EPUB), for the Annotations split.
    @State var currentVisibleRange: ClosedRange<Double>?
    /// Task 0182: the top-right bookmark button (filled icon, toggle). Made
    /// once per reader; the format host attaches its page to it.
    @State var bookmarkController: ReaderBookmarkController?
    /// Whole-book plain text for read-aloud, loaded lazily on first speaker tap.
    @State var ttsBookText: TTSBookText?
    /// Task 0101: the open Shpindex position offer for this book, if any.
    @State var positionOffer: ShpindexPositionOfferInfo?
    /// Task 0101: the offer rev the reader closed without answering (until next open).
    @State var closedPositionOfferRev: Int64?
    /// Task 0105: orders offer answers against sync refreshes.
    @State var positionOfferGate = ShpindexPositionOfferGate()
    @Environment(\.shpindexSync) var shpindexSync
    /// Task 0180/0197: reading sessions and finishing a book at its end.
    @Environment(\.readingSessions) var readingSessions
    @State var endDetector = ReadingEndDetector()

    // MARK: - Coordinators

    @State var searchCoordinator = ReaderSearchCoordinator()
    /// Feature #61 WI-4: drives the Book Details sheet's cover-replace
    /// PhotosPicker flow. Owned here (not inside `BookDetailsSheet`) so
    /// the pick survives the sheet's dismiss / re-present and its
    /// `coverVersion` bump re-renders the cover.
    @State var coverPickCoordinator = CoverPickCoordinator()

    /// Bug #142: per-reader instance token. Generated once per
    /// ReaderContainerView mount and threaded into both EPUB and Foliate
    /// bridges so the DebugBridge registry can disambiguate same-book
    /// reopens (a late didFinish from an outgoing webview cannot match
    /// the new reader's token even if the fingerprintKey matches).
    /// Used by the DEBUG-only registry API; the field itself is plain
    /// state with no Release-build cost beyond a UUID.
    @State private var readerToken: UUID = UUID()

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
        GeometryReader { outerGeometry in
        ZStack {
            if settingsStore.useCustomBackground {
                ThemeBackgroundView(settingsStore: settingsStore)
                    .ignoresSafeArea()
            }

            // Task 0042: the page's frame never depends on the chrome, so
            // showing or hiding it cannot reflow or shift the text.
            Group {
                if let fingerprint = DocumentFingerprint(canonicalKey: book.fingerprintKey) {
                    engineReaderView(fingerprint: fingerprint)
                        .environment(\.readerInstanceToken, readerToken)
                } else {
                    fingerprintErrorView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Task 0133: nor on the read-aloud bar, which is drawn over the
            // page. Insetting the page for it re-paginated the chapter, so the
            // page jumped when reading started and jumped back on Stop.
            .padding(.top, ReaderMarginInfo.pageTopInset(
                safeTop: outerGeometry.safeAreaInsets.top))

            // Drawn over the page.
            readerTopChrome(topSafeArea: outerGeometry.safeAreaInsets.top)
                .lowLightDimmed(.multiply, isActive: settingsStore.theme.supportsLowLight)
                .readerChromeVisible(isChromeVisible && !isDrawModeActive)
                .frame(maxHeight: .infinity, alignment: .top)
                .zIndex(1)

            // Task 0247: a book visited from an Updates note offers the way back: under the top
            // chrome when that is up, else in the bottom-leading corner below the readout (the
            // home-indicator strip), the one place over the page that holds no text.
            visitPill(safeArea: outerGeometry.safeAreaInsets, hudUp: isChromeVisible && !isDrawModeActive)

            // TTS control bar at the bottom (WI-B03)
            // Review r2/r3: tucked away (not stopped) while the spoken line is
            // under it, even with the chrome up; back after the next page turn
            // or when paused.
            if ttsService.state != .idle, !ttsService.isReadAloudBarCollapsed || ttsService.state == .paused {
                VStack {
                    Spacer()
                    TTSControlBar(
                        ttsService: ttsService,
                        settingsStore: settingsStore
                    )
                    .lowLightDimmed(.multiply, isActive: settingsStore.theme.supportsLowLight)
                    // Task 0133: the follow-along turns the page before the
                    // spoken line goes under the bar.
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: {
                        ttsService.readAloudBarTop = $0
                    }
                    .onDisappear { ttsService.readAloudBarTop = nil }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(2)
            }

            // Feature #60 WI-6c: the reader More-menu popover, anchored
            // to the `⋯` button in the top chrome. Floats above all
            // content + chrome; only present while the chrome is too,
            // so hiding the chrome dismisses it.
            if showMorePopover && isChromeVisible {
                readerMorePopoverOverlay(topSafeArea: outerGeometry.safeAreaInsets.top)
                    .lowLightDimmed(.multiply, isActive: settingsStore.theme.supportsLowLight)
                    .transition(.opacity)
                    .zIndex(3)
            }

            // Task 0101: "Your iPad is at … Go there?" — never blocks page turns.
            positionOfferOverlay(
                bottomSafeArea: outerGeometry.safeAreaInsets.bottom,
                hidden: isDrawModeActive || showMorePopover
            )
            .lowLightDimmed(.multiply, isActive: settingsStore.theme.supportsLowLight)
            .zIndex(2.5)

        }
        .background {
            Color(settingsStore.theme.backgroundColor).ignoresSafeArea()
        }
        .ignoresSafeArea(edges: .top)
        .edgeBrightnessGesture(isEnabled: !isDrawModeActive && !showMorePopover,
                               lowLight: settingsStore.theme.supportsLowLight)
        }
        .task(id: shpindexSync?.inkRevision) {
            await refreshPositionOffer()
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
        .modifier(GoToPageObservers(pageMap: $pageMap, theme: settingsStore.theme))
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
        .toolbar(showsSystemNavigationBar ? .visible : .hidden, for: .navigationBar)
        .statusBarHidden(!isChromeVisible && !showsSystemNavigationBar)
        // Feature #60 WI-10: tint the status bar to match the reader
        // theme. `preferredColorScheme` resolves to `.dark` for the
        // dark-family themes (Dark / Photo) so the status-bar
        // text stays light-on-dark, and `.light` for Paper / Sepia so
        // it stays dark-on-light. WI-11 migrated `theme` to
        // `ReaderThemeV2`, so the token is read directly.
        .preferredColorScheme(settingsStore.theme.preferredColorScheme)
        .modifier(ReaderKeepAwakeModifier(
            settingsStore: settingsStore, isSpeaking: ttsService.state == .speaking,
            activitySignal: AnyHashable([
                showSettings, showBookDetails, showSearch, showShareSheet,
                showMorePopover, isChromeVisible, annotationsRoute != nil,
            ])))
        .modifier(ReaderLookupTranslateAttachment())
        .modifier(ReadingSessionTracking(
            fingerprintKey: book.fingerprintKey, format: book.format,
            isSpeaking: ttsService.state == .speaking, detector: endDetector,
            currentLocator: currentLocator, token: readerToken))
        .onAppear { attachTTSRemote(); setUpBookmarks() }
        .modifier(ReaderReadAloudObserver(
            speakSelection: { info in
                // Task 0126: EPUB reads the book on from the selection (the
                // follow-along maps whole-book offsets); others speak the text.
                if let anchor = info.ttsAnchor {
                    startReadAloud(at: anchor)
                } else {
                    ttsService.startReading(text: info.selectedText, fromOffset: 0)
                }
            }
        ))
        .onReceive(NotificationCenter.default.publisher(for: .readerVisibleRangeDidChange)) { notification in
            guard notification.readerToken == nil || notification.readerToken == readerToken else { return }
            if currentVisibleRange != notification.visibleRange { currentVisibleRange = notification.visibleRange }
        }
        .onChange(of: annotationsRoute != nil) { _, isOpen in
            // Task 0223: the range is read fresh when the sheet opens.
            if isOpen {
                NotificationCenter.default.post(
                    name: .readerRefreshVisibleRange, object: nil, userInfo: ReaderEventSource.userInfo(readerToken))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .readerPositionDidChange)) { notification in
            guard let locator = notification.object as? Locator else { return }
            currentLocator = locator
            currentVisibleRange = notification.visibleRange
            #if DEBUG
            // Bug #257: surface the live reading position into the DebugBridge
            // probe so `snapshot.position` reflects where the reader actually
            // is — including after an `open?position=N` seek. The string shape
            // mirrors the `open?position=` URL grammar per format so a
            // round-trip (seek then snapshot) is symmetric.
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
        // `shpindle-debug://tts?action=start` after opening a book.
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
        #endif
        // PERF: Single deferred .task for all non-critical setup.
        // Per-book settings + TOC prep deferred to avoid contending with the
        // format host's file-open .task.
        .task {
            // Per-book settings (bug #84) — fast file read, do first.
            // Task 0231: also marks the store per-book so edits stay out of
            // the global defaults.
            PerBookSettingsStore.applyOnOpen(
                to: settingsStore,
                fingerprintKey: book.fingerprintKey,
                baseURL: Self.perBookSettingsBaseURL
            )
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
        // Task 0115: hosted here, not in the TTS bar, so previewing a voice
        // (which stops read-aloud and removes the bar) can't dismiss it.
        .sheet(isPresented: $ttsService.isVoicePickerPresented) {
            TTSVoicePickerSheet(ttsService: ttsService)
                .lowLightDimmed(.overlay, isActive: settingsStore.theme.supportsLowLight)
        }
        .sheet(isPresented: $showSettings) {
            ReaderSettingsPanel(
                store: settingsStore,
                bookFingerprintKey: book.fingerprintKey,
                perBookBaseURL: Self.perBookSettingsBaseURL,
                formatCapabilities: BookFormat(rawValue: book.format.lowercased())?.capabilities,
                bookFormat: BookFormat(rawValue: book.format.lowercased())
            )
                .lowLightDimmed(.overlay, isActive: settingsStore.theme.supportsLowLight)
                .presentationDetents([.medium, .large])
                .presentationContentInteraction(.resizes)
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
                .lowLightDimmed(.overlay, isActive: settingsStore.theme.supportsLowLight)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSearch) {
            searchSheet
                .lowLightDimmed(.overlay, isActive: settingsStore.theme.supportsLowLight)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        // Feature #60 WI-6c: the More-menu "Share book" row presents
        // the system share sheet for the book file. Reuses the
        // library's `ShareSheet` (book-file `UIActivityViewController`).
        .sheet(isPresented: $showShareSheet) {
            ShareSheet(book: book)
        }
        .sheet(item: $reportModel) { ReportProblemSheet(model: $0) }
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
            // Design `shpindle-book-details.jsx` sizes the stacked sheet
            // at 660pt — a tall partial sheet, not full-height; `.large`
            // is offered so the user can expand it.
            bookDetailsSheet
                .lowLightDimmed(.overlay, isActive: settingsStore.theme.supportsLowLight)
                .presentationDetents([.height(660), .large])
                .presentationDragIndicator(.visible)
        }
        // Search setup deferred until search sheet opens (bug #64)
        .onChange(of: showSearch) { _, isShowing in
            if isShowing { ensureSearchReady() }
        }
        // Feature #62: the bug-#64 `.onChange(of: showAnnotationsPanel)`
        // deferred-TOC call is dropped — `ensureTOCReady()` is now an
        // eager preload in the reader-load `.task` above, so the TOC is
        // ready before the Contents chrome button is reachable.
        // Bug #238 (DEBUG-only): kill the bridge-search task so a late result
        // tap can never post `.readerNavigateToLocator` after the reader closes.
        // Task 0205: marked on appear, so a kill right after opening still
        // comes back; a launch reopens it only once it has survived loading
        // (below) or the app reached the background with it open (ShpindleApp).
        .onAppear {
            // Task 0240: keyboard show/hide is logged while a reader is up.
            NoteKeyboardTelemetry.readerAppeared()
            let restore = OpenBookRestore()
            restore.markOpening(book.fingerprintKey)
            if UIApplication.shared.applicationState == .background { restore.markSurvived(book.fingerprintKey) }
        }
        .task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            OpenBookRestore().markSurvived(book.fingerprintKey)
        }
        // Task 0107: the device library defers evicting a book while it is open.
        .marksBookOpen(book.fingerprintKey)
        // Task 0182: a bookmark tap the store refused.
        .alert(
            "Bookmark",
            isPresented: Binding(
                get: { bookmarkController?.failureMessage != nil },
                set: { if !$0 { bookmarkController?.failureMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { bookmarkController?.failureMessage = nil }
        } message: {
            Text(bookmarkController?.failureMessage ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: .readerPopped)) { _ in
            ttsStartTask?.cancel()
            ttsStartTask = nil
        }
        .onDisappear {
            // Not read-aloud teardown: onDisappear also fires when a full-screen
            // sheet covers the reader. TTSService ends on `.readerPopped` (0232).
            bookmarkController?.stop()
            NoteKeyboardTelemetry.readerDisappeared()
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
        // Bug #126: wire jsEvaluator for EPUB. The closure captures the
        // book's fingerprintKey and pulls the registry's keyed navigator ref
        // at call-time, so a late binding from an outgoing reader is never
        // matched against an incoming probe. Compare on the typed enum, not
        // the raw string.
        if resolvedFingerprintFormat == .epub {
            let key = book.fingerprintKey
            let token = readerToken
            probe.jsEvaluator = { @MainActor script in
                guard let navigator = DebugReaderRegistry.shared.readiumNavigator(for: key, token: token) else {
                    throw DebugReaderProbeError.evalUnsupported(format: "epub")
                }
                return try await navigator.evaluateJavaScriptValue(script)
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

    /// Fades the reader chrome while keeping the reading viewport fixed.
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

    /// Task 0055: a book with no reader has no page to tap, so the reader chrome
    /// never appears. The system bar supplies Back and the back swipe instead.
    nonisolated static func showsSystemNavigationBar(format: BookFormat) -> Bool {
        switch ReaderEngine.resolve(format: format) {
        case .unsupported, .unsupportedKindle: true
        case .epubReadium, .pdfKit: false
        }
    }

    var showsSystemNavigationBar: Bool {
        Self.showsSystemNavigationBar(format: resolvedFingerprintFormat)
    }

    /// Task 0023 (finding #9): ink drawing is only supported by the Readium EPUB engine.
    nonisolated static func supportsInkDrawing(format: BookFormat) -> Bool {
        ReaderEngine.resolve(format: format) == .epubReadium
    }

    /// Whether the currently open book's reader engine supports ink drawing.
    var supportsInkDrawing: Bool {
        Self.supportsInkDrawing(format: resolvedFingerprintFormat)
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
    @ViewBuilder
    func engineReaderView(fingerprint: DocumentFingerprint) -> some View {
        switch ReaderEngine.resolve(format: fingerprint.format) {
        case .epubReadium:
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
                },
                bookmarks: bookmarkController
            )
            // Task 0237: the note keyboard (a sheet or the highlight card editing a
            // note) floats over the page. Insetting the page for it repaginated the
            // chapter and moved the highlight out of sight. (PDF does the same in
            // PDFReaderContainerView, leaving its password prompt keyboard-aware.)
            .ignoresSafeArea(.keyboard, edges: .bottom)
        case .pdfKit:
            PDFReaderHost(
                fileURL: resolvedFileURL,
                fingerprint: fingerprint,
                modelContainer: modelContext.container,
                ttsService: ttsService,
                settingsStore: settingsStore,
                isChromeVisible: isChromeVisible,
                bookmarks: bookmarkController
            )
        case .unsupportedKindle:
            unsupportedKindleView
        case .unsupported:
            unsupportedFormatView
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

    /// Old Kindle entries have no on-device reader; the library can delete them.
    var unsupportedKindleView: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.questionmark")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text(ImportError.kindleNeedsShpindexMessage)
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            unsupportedFormatCloseButton
        }
        .padding(32)
        .accessibilityIdentifier("unsupportedKindleView")
    }

    /// Shown for a library row whose format has no reader any more (TXT,
    /// Markdown). The row stays deletable from the library.
    var unsupportedFormatView: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.questionmark")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text(Self.unsupportedFormatMessage)
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            unsupportedFormatCloseButton
        }
        .padding()
        .accessibilityIdentifier("unsupportedFormatView")
    }

    private var unsupportedFormatCloseButton: some View {
        Button("Close") { dismiss() }
            .buttonStyle(.borderedProminent)
    }

    static let unsupportedFormatMessage = "This format is no longer supported"
}

/// Dedicated `ViewModifier` for the selection-popover "Read"
/// (`.readerReadAloudRequested`) action. Factored out of
/// `ReaderContainerView.body` so the body stays under SwiftUI's
/// type-inference budget. "Read" starts read aloud at the selection (preempts
/// the current session).
private struct ReaderReadAloudObserver: ViewModifier {
    let speakSelection: (TextSelectionInfo) -> Void

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .readerReadAloudRequested)) { notification in
                guard let info = notification.object as? TextSelectionInfo else { return }
                guard !info.selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                speakSelection(info)
            }
    }
}
