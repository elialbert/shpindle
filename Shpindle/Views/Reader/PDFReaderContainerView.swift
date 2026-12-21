// Purpose: SwiftUI container for the PDF reader. Composes the PDFViewBridge
// with loading/error/password overlays, reading progress bar, session chrome,
// and PDF text selection / highlight annotation pipeline.
//
// Key decisions:
// - Owns PDFReaderViewModel lifecycle (close on disappear).
// - Bridge calls ViewModel directly (no delegate protocol needed).
// - Bridge is always mounted; loading/password/error are overlays.
// - Shows password prompt overlay for encrypted PDFs.
// - ReadingProgressBar wired via PDFProgressHelper for page-level scrubbing.
// - Page indicator and session time overlay at bottom.
// - Observes .readerTextSelected for PDF annotation creation via PDFAnnotationBridge.
// - Text selection shows the shared selection menu (colors, Copy, Note).
// - "Add Note" opens a TextEditor sheet and persists highlight with note text.
// - Highlights stored in SwiftData (non-destructive — not written into the PDF file).
// - After persisting a highlight, passes anchor to bridge for visible annotation creation.
// - On document open, fetches saved highlights and passes to bridge for restoration.
// - Posts .readerPositionDidChange notification for the live locator.
//
// @coordinates-with: PDFReaderViewModel.swift, PDFViewBridge.swift,
//   PDFPasswordPromptView.swift, ReadingProgressBar.swift, PDFProgressHelper.swift,
//   PDFAnnotationBridge.swift, HighlightPersisting.swift, PDFPageNavigator.swift

#if canImport(UIKit)
import SwiftUI
import SwiftData
import PDFKit
import UIKit

/// Container view for the PDF reader screen.
struct PDFReaderContainerView: View {
    let fileURL: URL
    let viewModel: PDFReaderViewModel
    var modelContainer: ModelContainer?
    var ttsService: TTSService?
    /// Bug #198: settings store threaded so the PDFView gutter background can
    /// flip to match the current reader theme (Feature #60 WI-11: the
    /// 4-theme `ReaderThemeV2` — Paper / Sepia / Dark / Photo).
    /// Optional to preserve source-compatibility for existing callers; nil
    /// means the bridge falls back to PDFKit's default gutter color.
    var settingsStore: ReaderSettingsStore?

    /// Task 0099: teammates' read-only highlights, drawn in their own renderer.
    @State var teamPresence = TeamPresenceController()
    @State var teammateRenderer = PDFTeammateAnnotationRenderer()

    @State var password: String = ""
    @State var submittedPassword: String?
    @State var passwordAttemptId: Int = 0
    /// The page to show; a new request (even for the same page) navigates.
    @State var restoredPage: PDFPageRequest?
    /// Task 0180: this reader's token, carried on the positions and page maps it posts.
    @Environment(\.readerInstanceToken) private var readerInstanceToken
    @State var readingProgress: Double = 0
    /// Task 0114: the scrubber's drag preview. Read only by the chrome, so a
    /// drag tick does not re-render this view or the PDF bridge.
    @State var scrubPreview = ReaderScrubPreviewModel()
    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) private var scenePhase
    /// Mirrors ReaderContainerView's chrome toggle so the bottom overlay hides with the nav bar.
    var isChromeVisible = true
    /// Task 0182: the top-right bookmark button's state; this view tells it
    /// about the page on screen.
    var bookmarks: ReaderBookmarkController? = nil
    @State var bookmarkToken: UUID?
    /// Pending PDF text selection event for highlight action menu.
    @State var pendingSelectionEvent: ReaderSelectionEvent?
    /// Identifies the selection the open selection menu acts on.
    @State var pdfSelectionToken: UUID?
    /// Incremented to make the bridge drop PDFKit's selection.
    @State var clearSelectionID = 0
    /// Top of the bottom bar in window space; the selection menu stays above it.
    @State private var bottomChromeTop: CGFloat?
    /// Nil while the initial page and its saved annotations are being loaded.
    @State var savedHighlightRecords: [HighlightRecord]?
    /// True once the open restore has started, so a re-run of the open task doesn't repeat it.
    @State var isRestoringOnOpen = false
    @State var openRevealDeadlineTask: Task<Void, Never>?
    /// Pending highlight to create as a visible annotation after persist.
    @State var pendingHighlightPayload: PDFHighlightNotificationPayload?
    /// Incremented each time a new highlight is persisted, triggers updateUIView.
    @State var pendingHighlightId: Int = 0
    /// Whether the note input sheet is visible.
    @State var showNoteSheet = false
    /// Phase R4: highlight renderer and coordinator.
    @State var highlightRenderer = PDFHighlightRenderer()
    @State var highlightCoordinator: HighlightCoordinator?
    /// Text input for the note being added.
    @State var noteText = ""
    /// Temporary search highlight text quote for navigating to search results (bug #43).
    /// Set when receiving .readerNavigateToLocator with textQuote, cleared after display.
    @State private var searchHighlightText: String?
    /// Page navigator for tap zone integration (WI-B09).
    @State private var pageNavigator = PDFPageNavigator()
    @State private var pageTurnHaptic = PageTurnHaptic()
    /// Task 0159: Back/Forward over jumps, saved per book.
    @State var jumpHistory = PDFJumpHistory()
    /// Task 0159: the page the open deadline revealed early; a later move
    /// means the reader navigated.
    @State var earlyRevealPage: Int?

    var body: some View {
        #if DEBUG
        let _ = ReaderScrubDragTrace.hostBodyEvaluated()
        #endif
        ZStack {
            // Bug #214 / GH #834: scope `pdfReaderContainer` to the PDF
            // content bridge ONLY. A container `.accessibilityIdentifier`
            // propagates onto every descendant accessibility element;
            // applied to the whole `body` ZStack it clobbered
            // `ReaderBottomChrome`'s toolbar buttons (`readerDisplayButton`
            // / `readerNotesButton`). Scoped to just the bridge it must
            // also NOT reach the password / loading / error overlays —
            // those carry their own identifiers (`pdfPasswordField`,
            // `pdfReaderLoading`, `pdfReaderError`, …) and stay separate
            // ZStack siblings. Same fix as Bug #209 / GH #804 Cause B.
            Group {
                // Bridge is always mounted so PDFDocument stays loaded
                PDFViewBridge(
                    url: fileURL,
                    restorePage: restoredPage,
                    password: submittedPassword,
                    passwordAttemptId: passwordAttemptId,
                    viewModel: viewModel,
                    highlightRecords: savedHighlightRecords,
                    pendingHighlight: pendingHighlightPayload,
                    pendingHighlightId: pendingHighlightId,
                    clearSelectionID: clearSelectionID,
                    isSelectionMenuActive: pdfSelectionToken != nil,
                    searchHighlightText: searchHighlightText,
                    highlightRenderer: highlightRenderer,
                    teammateRenderer: teammateRenderer,
                    theme: settingsStore?.theme,
                    // Bug #239 — gate side-tap → page-turn dispatch in the
                    // bridge's tap recognizer on the current layout. PDF's
                    // singlePageContinuous display means scroll is the
                    // default mode; in `.paged` layout the left/right
                    // zones produce `.readerNextPage` / `.readerPreviousPage`
                    // (PDFPageNavigator's observer turns the PDFKit page).
                    layout: settingsStore?.epubLayout
                )
                .accessibilityIdentifier("pdfReaderContent")
                // Task 0159: PDFKit follows internal links itself; the bridge reports them.
                .onReceive(NotificationCenter.default.publisher(for: .readerPDFLinkFollowed)) {
                    recordLinkFollowed($0)
                }
            }
            .accessibilityIdentifier("pdfReaderContainer")
            // Task 0152: in the Dark theme the page (the biggest bright area in
            // the app) dims with the screen. One black layer; highlights and ink
            // dim with the page, so they keep their contrast against it.
            .lowLightDimmed(.overlay, isActive: (settingsStore?.theme ?? .default).supportsLowLight)
            .padding(.bottom, ReaderMarginInfo.pageBottomMargin)
            // Task 0237: the note keyboard floats over the page, but not over the
            // password prompt below, whose field must stay above it.
            .ignoresSafeArea(.keyboard, edges: .bottom)
            // Overlays on top of the bridge — separate ZStack siblings so
            // `pdfReaderContainer` does not propagate onto their own
            // identifiers (Bug #214).
            if viewModel.needsPassword {
                passwordOverlay
            }

            if viewModel.isLoading || (viewModel.isDocumentLoaded && savedHighlightRecords == nil) {
                loadingOverlay
            }

            // Not while the password prompt is up: it shows the message inline, and
            // a full-screen overlay would cover the field (a wrong password trapped the user).
            if viewModel.showsErrorOverlay, let errorMessage = viewModel.errorMessage {
                errorOverlay(message: errorMessage)
            }
        }
        // Task 0042: the chrome is drawn over the page.
        .overlay(alignment: .bottom) {
            bottomOverlay
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: {
                    bottomChromeTop = $0
                }
                .readerChromeVisible(isBottomChromeShown)
                .ignoresSafeArea(.keyboard, edges: .bottom)
        }
        // Feature #64 WI-7: a tap on a persisted PDF highlight annotation
        // opens the unified cross-format highlight-action popover (color /
        // note / copy / share / delete) — superseding feature #55's note
        // preview and feature #53's long-press delete `UIMenu`. `mutating`
        // is the PDF `HighlightCoordinator`.
        .unifiedHighlightPopoverPresenterIfAvailable(
            modelContainer: modelContainer,
            bookFingerprintKey: viewModel.bookFingerprintKey,
            mutating: highlightCoordinator,
            theme: settingsStore?.theme ?? .default
        )
        .modifier(TeamPresenceLifecycle(controller: teamPresence, fingerprint: viewModel.bookFingerprint))
        .modifier(TeammateAnnotationsPainter(
            controller: teamPresence, bookKey: viewModel.bookFingerprintKey,
            isLowLight: (settingsStore?.theme ?? .default).supportsLowLight,
            pdfAnchor: { [teammateRenderer] in teammateRenderer.anchor(forTeammateId: $0) }
        ) { [teammateRenderer, highlightRenderer] set in
            Self.bindOwn(teammateRenderer, to: highlightRenderer)
            teammateRenderer.setDisplays(set.displays, me: set.me)
        })
        // The document loads after the first poll can land; redraw against it.
        .onChange(of: viewModel.isDocumentLoaded) { _, loaded in
            if loaded {
                Self.bindOwn(teammateRenderer, to: highlightRenderer)
                teammateRenderer.refresh()
            }
        }
        // Task 0247: a visit from an Updates note saves nothing until it becomes reading.
        .readerVisitEvents(bookKey: viewModel.bookFingerprintKey) { [viewModel] event in
            switch event {
            case .start:
                viewModel.isVisiting = true
                jumpHistory.isPaused = true
            case .promoted:
                viewModel.visitBecameReading()
                jumpHistory.noteLocation(viewModel.currentPageIndex)
                jumpHistory.isPaused = false
            default: break
            }
        }
        .task {
            // Task 0247: opened for an Updates note: a visit until it becomes reading.
            if ReaderVisit.shared.isVisiting(viewModel.bookFingerprintKey) {
                viewModel.isVisiting = true
                jumpHistory.isPaused = true
            }
            // Task 0195: the EPUB reader's idle web views are no use here.
            ReaderWebViewPrewarm.pdfReaderOpened()
            viewModel.beginLoading()
            // Task 0160: the saved place and history load with the document.
            beginOpeningIfNeeded()
        }
        .onDisappear { closeSaving() }
        #if DEBUG
        // Task 0225: the render harness reads the HUD's state from its log. PDF
        // only: an EPUB log's waits expect `settled` as its newest line.
        .onChange(of: isChromeVisible) { _, visible in ReaderRenderRecorder.chrome(visible: visible) }
        #endif
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .background, .inactive:
                viewModel.traceSnapshot("background")
                backgroundSaving()
            case .active:
                viewModel.traceSnapshot("foreground")
            @unknown default:
                break
            }
        }
        .task(id: viewModel.isDocumentLoaded) {
            await restoreOnOpen()
        }
        // Task 0182: attach once the container's controller exists.
        .onChange(of: bookmarks.map(ObjectIdentifier.init), initial: true) { _, _ in
            guard let bookmarks, bookmarkToken == nil else { return }
            bookmarkToken = bookmarks.attach(bookmarkPage)
        }
        .onDisappear {
            if let bookmarks, let bookmarkToken { bookmarks.detach(bookmarkToken) }
            bookmarkToken = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .readerNextPage)) { _ in
            guard viewModel.isDocumentLoaded else { return }
            turnPage { $0.nextPage() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .readerPreviousPage)) { _ in
            guard viewModel.isDocumentLoaded else { return }
            turnPage { $0.previousPage() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .readerNavigateToLocator)) { notification in
            guard let locator = notification.object as? Locator,
                  let page = locator.page else { return }
            jump(toPage: page, source: ReaderNavigationIntent.source(from: notification.userInfo))
            // Show search highlight at the match location (bug #43)
            if let textQuote = locator.textQuote,
               !textQuote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                searchHighlightText = textQuote
            }
        }
        .onChange(of: viewModel.totalPages, initial: true) { _, total in
            NotificationCenter.default.post(
                name: .readerPageMapDidChange, object: ReaderPageMap.pdf(totalPages: total),
                userInfo: ReaderEventSource.userInfo(readerInstanceToken))
        }
        .onChange(of: viewModel.isOpenPositionSettled, initial: true) { _, _ in
            // Task 0180: say where the book opened, once the saved page is placed
            // (not the placeholder page 0). A book opened on its current page
            // never changes `currentPageIndex`, so nothing else would.
            guard let locator = viewModel.settledOpeningLocator else { return }
            NotificationCenter.default.post(
                name: .readerPositionDidChange, object: locator,
                userInfo: ReaderEventSource.userInfo(readerInstanceToken))
        }
        .onReceive(NotificationCenter.default.publisher(for: .readerGoToFraction)) { note in
            guard viewModel.isDocumentLoaded, let fraction = note.object as? Double else { return }
            let page = PDFProgressHelper.pageForSeekValue(seekValue: fraction, totalPages: viewModel.totalPages)
            jump(toPage: page, source: .goToPage)
        }
        .onChange(of: viewModel.currentPageIndex) { _, newPage in
            readingProgress = PDFProgressHelper.progressForPage(
                currentPageIndex: newPage,
                totalPages: viewModel.totalPages
            )
            // Keep page navigator in sync with PDFView scroll (WI-B09)
            pageNavigator.syncCurrentPage(newPage, totalPages: viewModel.totalPages)
            // Notify ReaderContainerView of the live position.
            jumpHistory.noteLocation(newPage)
            // Task 0182: the bookmark icon follows the page on screen.
            bookmarks?.pageDidChange()
            let locator = viewModel.makeCurrentLocator()
            NotificationCenter.default.post(
                name: .readerPositionDidChange, object: locator,
                userInfo: ReaderEventSource.userInfo(readerInstanceToken)
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: .readerTextSelected)) { notification in
            guard let event = notification.object as? ReaderSelectionEvent else { return }
            requestSelectionMenu(for: event)
        }
        .onReceive(NotificationCenter.default.publisher(for: .readerHighlightRequested)) { note in
            handleSelectionHighlightRequested(note)
        }
        .onReceive(NotificationCenter.default.publisher(for: .readerAnnotationRequested)) { note in
            handleSelectionNoteRequested(note)
        }
        // Bug #88: re-render highlights after annotation import
        .onReceive(NotificationCenter.default.publisher(for: .readerHighlightsDidImport)) { _ in
            if let coordinator = highlightCoordinator {
                // Task 0227: the restore re-folds replies (`onChange`, set in `bindOwn`).
                Task { await coordinator.restoreAll() }
            }
        }
        // Phase R4b: delegate highlight removal to coordinator (fixes bug #87)
        .onReceive(NotificationCenter.default.publisher(for: .readerHighlightRemoved)) { notification in
            guard let idString = notification.object as? String,
                  let highlightId = UUID(uuidString: idString) else { return }
            if let coordinator = highlightCoordinator {
                // Task 0227: a deleted reply takes its badge off the root (`onChange`).
                Task { await coordinator.handleRemoval(highlightId: highlightId) }
            } else {
                // Fallback: direct renderer removal
                highlightRenderer.remove(id: highlightId)
            }
            savedHighlightRecords?.removeAll { $0.highlightId == highlightId }
        }
        .selectionPopoverPresenter(
            theme: settingsStore?.theme ?? .default,
            actions: SelectionPopoverActionRow.menu(readAloud: false),
            bottomObstructionTop: isBottomChromeShown ? bottomChromeTop : nil,
            onDismiss: { endSelection() },
            // PDFKit already dropped it; clearing again could hit a newer one.
            onSelectionLost: { pdfSelectionToken = nil },
            // Task 0194: a dropped request leaves no live token behind.
            onRequestIgnored: { pdfSelectionToken = nil },
            onSelectionUsed: { endSelection() }
        )
        .sheet(isPresented: $showNoteSheet) {
            pdfNoteInputSheet
                .lowLightDimmed(.overlay, isActive: (settingsStore?.theme ?? .default).supportsLowLight)
        }
    }

    /// Leaving the PDF: closes the view model; task 0159: history writes land first.
    private func closeSaving() {
        viewModel.traceSnapshot("close")
        // Task 0159: an open still in flight must not install now. Task 0160:
        // jumps made during it are saved once its saved place is read.
        // Task 0165: the position save joins the reopen barrier too.
        let viewModel = viewModel
        let saved = jumpHistory.endSession { await viewModel.close() }
        let bgTaskID = UIApplication.shared.beginBackgroundTask(expirationHandler: nil)
        Task {
            await saved?.value
            await ReaderJumpHistoryStore.shared.flushed()
            if bgTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(bgTaskID)
            }
        }
    }

    /// Going to the background: saves; task 0159: history writes land first.
    private func backgroundSaving() {
        let earlyJumps = jumpHistory.flush()
        let bgTaskID = UIApplication.shared.beginBackgroundTask(expirationHandler: nil)
        Task {
            await viewModel.onBackground()
            await earlyJumps?.value
            await ReaderJumpHistoryStore.shared.flushed()
            if bgTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(bgTaskID)
            }
        }
    }

    private var isBottomChromeShown: Bool {
        viewModel.isDocumentLoaded && isChromeVisible && (ttsService?.state ?? .idle) == .idle
    }

    /// The longest the page stays covered waiting for its saved page and highlights.
    /// Both are store reads that normally take a few ms.
    static let openRevealDeadline: Duration = .seconds(1)

    private func restoreOnOpen() async {
        guard viewModel.isDocumentLoaded, savedHighlightRecords == nil, !isRestoringOnOpen else { return }
        isRestoringOnOpen = true
        let opening = beginOpeningIfNeeded()
        let historySession = jumpHistory.currentSession
        let key = viewModel.bookFingerprintKey
        let persistence = modelContainer.map { PersistenceActor(modelContainer: $0) }
        if let persistence {
            highlightCoordinator = HighlightCoordinator(
                renderer: highlightRenderer,
                persistence: persistence,
                bookFingerprintKey: key
            )
        }
        // Unstructured tasks: a cancelled `.task` must not leave the page covered.
        openRevealDeadlineTask = Task {
            try? await Task.sleep(for: Self.openRevealDeadline)
            guard !Task.isCancelled else { return }
            revealOpenedPDF(records: [])
            earlyRevealPage = viewModel.currentPageIndex
        }
        Task {
            async let records = (try? persistence?.fetchHighlights(forBookWithKey: key)) ?? []
            // Task 0160: the page shown and the history come from one read,
            // placed as soon as it lands (not after the highlights), so the
            // history is installed before the page is revealed.
            placeOpenedPDF(await opening.value, session: historySession)
            let loadedRecords = await records
            openRevealDeadlineTask?.cancel()
            openRevealDeadlineTask = nil
            revealOpenedPDF(records: loadedRecords)
            isRestoringOnOpen = false
            viewModel.traceSnapshot("open")
            // Task 0205: the footprint with the PDF on screen.
            ReaderMemoryMarks.resetTurns()
            ReaderMemoryMarks.record(.readerOpen)
            await viewModel.updateLastOpened()
        }
    }

    /// Task 0160: starts reading the book's saved place and history (one
    /// snapshot), once per reader.
    @discardableResult
    private func beginOpeningIfNeeded() -> Task<PDFOpening, Never> {
        if let load = jumpHistory.openingLoad { return load }
        let key = viewModel.bookFingerprintKey
        let persistence = modelContainer.map { PersistenceActor(modelContainer: $0) }
        let viewModel = viewModel
        jumpHistory.beginSession(key: key) {
            await Self.loadOpening(key: key, persistence: persistence) { await viewModel.loadSavedLocator() }
        }
        guard let load = jumpHistory.openingLoad else { return Task { PDFOpening() } }
        // Task 0165: the read sees the saved place, never this reader's own write.
        viewModel.holdPositionWrites(until: Task { _ = await load.value })
        return load
    }

    /// Task 0160: moves to the saved page unless the reader already navigated
    /// (a jump, a link, scrolling after the deadline reveal), then installs
    /// the history. The page is set under the cover; the reveal never moves it.
    private func placeOpenedPDF(_ opening: PDFOpening, session: Int) {
        let maxPage = max(viewModel.totalPages - 1, 0)
        let savedPage = opening.position.locator?.page.map { min(max($0, 0), maxPage) }
        let readerMoved = jumpHistory.readerMoved(
            earlyRevealPage: earlyRevealPage, currentPage: viewModel.currentPageIndex)
        PositionTrace.noteIntent(.programmatic("restore"))
        let opened = viewModel.restorePosition(from: opening.position.locator, readerMoved: readerMoved)
        PositionTrace.clearIntent()
        if viewModel.isVisiting, let page = opening.position.locator?.page {
            ReaderVisit.shared.noteSavedPlace(
                PositionTrace.Spot(page: page + 1, pageCount: viewModel.totalPages), forBook: viewModel.bookFingerprintKey)
        }
        if let opened {
            restoredPage = PDFPageRequest(page: opened)
            pageNavigator.syncCurrentPage(opened, totalPages: viewModel.totalPages)
        }
        jumpHistory.install(
            opening.record, key: viewModel.bookFingerprintKey,
            openingAt: savedPage, openedFromSync: opening.position.cameFromSync,
            location: opened,
            readerMoved: readerMoved, session: session)
    }

    /// Shows the page with its highlights. If the deadline already showed it,
    /// adds the highlights that arrived late. Never moves the page.
    private func revealOpenedPDF(records: [HighlightRecord]) {
        pageNavigator.totalPages = viewModel.totalPages
        guard let shown = savedHighlightRecords else {
            savedHighlightRecords = records
            return
        }
        let shownIDs = Set(shown.map(\.highlightId))
        let late = records.filter {
            !shownIDs.contains($0.highlightId) && !highlightRenderer.holds($0.highlightId)
        }
        late.forEach(highlightRenderer.apply(record:))
        savedHighlightRecords = shown + late
    }

    /// A tap-zone page turn. Restores and jumps set the page directly.
    private func turnPage(_ move: (BasePageNavigator) -> Void) {
        let haptic = pageTurnHaptic
        let enabled = settingsStore?.hapticOnPageTurn == true
        guard let page = Self.turnPage(
            navigator: pageNavigator, viewModel: viewModel, history: jumpHistory,
            turn: { haptic.turn($0, enabled: enabled, move) }) else { return }
        restoredPage = PDFPageRequest(page: page)
    }
}
extension PDFReaderContainerView {
    /// Task 0182: the PDF page on screen, for the bookmark button. A bookmark
    /// is on the page when it names that page index.
    var bookmarkPage: ReaderBookmarkPage {
        let viewModel = viewModel
        return ReaderBookmarkPage(
            currentTarget: {
                guard viewModel.isDocumentLoaded, viewModel.isOpenPositionSettled else { return nil }
                return viewModel.makeCurrentLocator()
            },
            visibleIds: { bookmarks in
                guard viewModel.isDocumentLoaded else { return [] }
                let page = viewModel.currentPageIndex
                return Set(bookmarks.filter { $0.locator.page == page }.map(\.bookmarkId))
            }
        )
    }
}
#endif
