// Purpose: ViewModel for the PDF reader. Manages page tracking, position
// persistence via ReaderPositionService.
//
// Key decisions:
// - @Observable + @MainActor for SwiftUI integration.
// - Position persistence delegated to ReaderPositionService (WI-008a).
// - Lifecycle position saves delegated to ReaderLifecycleHelper (R6).
// - Page-based position using Locator.page (zero-based index).
// - Password flow: needsPassword drives UI, bridge callbacks confirm.
// - Empty PDF (0 pages): totalProgression = nil.
//
// @coordinates-with: ReaderLifecycleHelper.swift, ReaderPositionService.swift,
//   ReadingPositionPersisting.swift,
//   LocatorFactory.swift, PDFViewBridge.swift

import Foundation

/// ViewModel for the PDF reader screen.
@Observable
@MainActor
final class PDFReaderViewModel {

    // MARK: - Published State

    /// Current page index (zero-based).
    private(set) var currentPageIndex: Int = 0

    /// Total number of pages in the PDF.
    private(set) var totalPages: Int = 0

    /// Whether the PDF document has been loaded.
    private(set) var isDocumentLoaded: Bool = false

    /// Whether the document requires a password to open.
    private(set) var needsPassword: Bool = false

    /// Whether the file is currently loading.
    private(set) var isLoading: Bool = false

    /// Error message from the last failed operation.
    private(set) var errorMessage: String?

    /// Whether the page on screen is the reader's own: the saved position has
    /// been restored (or found absent), or the reader moved off the opening
    /// page first. Until then the opening page is a placeholder and must not
    /// be saved over the real position.
    private(set) var isOpenPositionSettled = false
    /// Task 0247: the book is visited from an Updates note: page changes are not saved (nor
    /// synced), and closing or backgrounding writes only a place scheduled before the visit.
    /// The container sets it on open and on a visit's start; `visitBecameReading` clears it.
    @ObservationIgnored var isVisiting = false
    /// Task 0247: the last place handed to the position service (what a visit leaves on disk).
    @ObservationIgnored private var lastScheduledLocator: Locator?

    /// Task 0165 (item 4): the page the open placed, held against PDFKit's
    /// own layout. PDFKit can report its first page (0) after the placement,
    /// even after it reached the placed page; that must not move the reader
    /// off the saved page. Ends when the reader moves the page (a scroll,
    /// pinch, link, turn or jump), after a few corrections, or after
    /// `placementHold`.
    @ObservationIgnored private var heldPlacement: (page: Int, corrections: Int, until: ContinuousClock.Instant)?
    static let maxPlacementCorrections = 3
    @ObservationIgnored var placementHold: Duration = .seconds(3)
    /// The page the open placed, while it is held.
    var heldPlacementPage: Int? {
        guard let held = heldPlacement, ContinuousClock.now < held.until else { return nil }
        return held.page
    }

    // MARK: - Computed State

    /// Total progression through the document (0.0 to 1.0). Nil for empty PDFs.
    var totalProgression: Double? {
        guard totalPages > 0 else { return nil }
        return Double(currentPageIndex) / Double(max(totalPages - 1, 1))
    }

    /// Display string for current page (1-based) / total.
    var pageIndicator: String {
        if totalPages == 0 {
            return "0 / 0"
        }
        return "\(currentPageIndex + 1) / \(totalPages)"
    }

    // MARK: - Dependencies

    /// The book's fingerprint.
    let bookFingerprint: DocumentFingerprint
    let bookFingerprintKey: String
    let lifecycle: ReaderLifecycleHelper
    private let positionStore: any ReadingPositionPersisting

    // MARK: - Init

    init(
        bookFingerprint: DocumentFingerprint,
        positionStore: any ReadingPositionPersisting,
        deviceId: String,
        positionSaveDebounceNs: UInt64 = 2_000_000_000,
        positionSaveSleep: @escaping DebounceSleep = DebounceSleeper.uptime
    ) {
        self.bookFingerprint = bookFingerprint
        self.bookFingerprintKey = bookFingerprint.canonicalKey
        self.positionStore = positionStore
        let posService = ReaderPositionService(
            bookFingerprintKey: bookFingerprint.canonicalKey,
            deviceId: deviceId,
            persistence: positionStore,
            debounceNanoseconds: positionSaveDebounceNs,
            sleep: positionSaveSleep
        )
        self.lifecycle = ReaderLifecycleHelper(
            bookFingerprint: bookFingerprint,
            positionService: posService,
            positionStore: positionStore
        )
    }

    #if DEBUG
    /// The pending debounced position save, for tests to await.
    var pendingPositionSaveForTests: Task<Void, Never>? { lifecycle.pendingPositionSaveForTests }
    #endif

    // MARK: - Document Lifecycle (called by bridge)

    /// Called when the PDFView successfully loads the document.
    func documentDidLoad(totalPages: Int) {
        self.totalPages = max(0, totalPages)
        self.isDocumentLoaded = true
        self.isLoading = false
        self.needsPassword = false
    }

    /// The full-screen error overlay shows for a load failure only. A rejected
    /// password keeps `needsPassword` true and shows its message inline in the
    /// prompt: an overlay would cover the field and trap the user.
    var showsErrorOverlay: Bool {
        errorMessage != nil && !isDocumentLoaded && !needsPassword
    }

    /// Called when the document requires a password.
    func documentNeedsPassword() {
        needsPassword = true
        isLoading = false
    }

    /// Called when the user submits a correct password.
    func passwordAccepted(totalPages: Int) {
        needsPassword = false
        errorMessage = nil
        documentDidLoad(totalPages: totalPages)
    }

    /// Called when the submitted password is rejected.
    func passwordRejected() {
        errorMessage = "Incorrect password. Please try again."
    }

    /// Marks the document as loading (called before bridge starts).
    func beginLoading() {
        isLoading = true
        errorMessage = nil
    }

    /// Called when the document fails to load from the bridge.
    func documentDidFailToLoad(error: String) {
        isLoading = false
        errorMessage = error
    }

    /// Restores saved position. Returns the page index to navigate to, or nil.
    /// Returns nil when the reader already moved to another page while the
    /// position was loading: the late saved page must not pull them back.
    func restorePosition() async -> Int? {
        restorePosition(from: await loadSavedLocator())
    }

    /// The saved position, nil if none or unreadable.
    func loadSavedLocator() async -> Locator? {
        try? await positionStore.loadPosition(bookFingerprintKey: bookFingerprintKey)
    }

    /// Task 0160: applies a saved position read elsewhere (the open's one
    /// snapshot). Nil when nothing is saved, or the reader already moved
    /// (`readerMoved`, or a page change settled the position): an open never
    /// pulls the reader back. Either way the opening position is settled.
    func restorePosition(from savedLocator: Locator?, readerMoved: Bool = false) -> Int? {
        // A failed or empty load leaves the opening page 0 as the position.
        defer { isOpenPositionSettled = true }
        guard !readerMoved, !isOpenPositionSettled, let savedPage = savedLocator?.page else { return nil }
        let clamped = clampPage(savedPage)
        currentPageIndex = clamped
        heldPlacement = (clamped, 0, ContinuousClock.now.advanced(by: placementHold))
        return clamped
    }

    /// Task 0165: the reader moves the page themselves (a scroll, pinch or
    /// link): PDFKit's reports are theirs now.
    func readerMovedPage() {
        heldPlacement = nil
    }

    /// Task 0165: this reader's position writes land only after `barrier`
    /// (the open's read of the saved place), so a delayed read never takes
    /// the reader's own write for the saved place it left from.
    func holdPositionWrites(until barrier: Task<Void, Never>) {
        lifecycle.holdPositionWrites(until: barrier)
    }

    /// Updates the lastOpenedAt timestamp for this book.
    func updateLastOpened() async {
        // Task 0247: not for a visit from an Updates note (see `visitBecameReading`).
        guard !isVisiting else { return }
        await lifecycle.updateLastOpened()
    }

    /// Task 0180: where the book opened, once the saved page is placed. Nil
    /// before (page 0 is a placeholder until then) and when nothing is loaded.
    var settledOpeningLocator: Locator? {
        isDocumentLoaded && isOpenPositionSettled ? makeCurrentLocator() : nil
    }

    /// Closes the reader and flushes its position.
    func close() async {
        await lifecycle.close(locator: flushLocator)
    }

    /// Called when the app moves to background while reader is open.
    /// Awaits the position save to guarantee it completes before iOS suspends.
    func onBackground() async {
        await lifecycle.onBackground(locator: flushLocator)
    }

    /// The place a close or background writes: the page on screen, or while visiting the place
    /// scheduled before the visit (nil if none: the saved place stays as it is).
    private var flushLocator: Locator? {
        if isVisiting { return lastScheduledLocator }
        return isDocumentLoaded && isOpenPositionSettled ? makeCurrentLocator() : nil
    }

    /// Task 0247: the visit became reading: the page on screen saves from now on.
    func visitBecameReading() {
        guard isVisiting else { return }
        isVisiting = false
        guard isDocumentLoaded, totalPages > 0, isOpenPositionSettled else { return }
        Task { await lifecycle.updateLastOpened() }
        schedulePositionSave(makeCurrentLocator())
    }

    private func schedulePositionSave(_ locator: Locator) {
        lastScheduledLocator = locator
        lifecycle.schedulePositionSave(locator: locator)
    }

    // MARK: - Page Changes (called by bridge)

    /// Called when the visible page changes in PDFView. Returns the page
    /// PDFKit must go to instead (task 0165): while the open's placement is
    /// held, a report of another page is PDFKit's own layout, not the reader.
    @discardableResult
    func pageDidChange(to pageIndex: Int) -> Int? {
        guard isDocumentLoaded, totalPages > 0 else { return nil }
        let clamped = clampPage(pageIndex)
        if let page = heldPlacementPage, let held = heldPlacement, clamped != page {
            guard held.corrections < Self.maxPlacementCorrections else {
                // PDFKit keeps showing another page: follow what is on screen.
                heldPlacement = nil
                return applyPageChange(clamped)
            }
            heldPlacement = (page, held.corrections + 1, held.until)
            return page
        }
        return applyPageChange(clamped)
    }

    private func applyPageChange(_ clamped: Int) -> Int? {
        if !isOpenPositionSettled {
            // PDFKit re-reporting the opening page is not the reader moving.
            guard clamped != currentPageIndex else { return nil }
            isOpenPositionSettled = true
        }
        let previousPage = currentPageIndex
        currentPageIndex = clamped
        if !isVisiting { schedulePositionSave(makeCurrentLocator()) }
        if clamped != previousPage { tracePageTurn(from: previousPage) }
        return nil
    }

    /// Task 0160 review: the reader chose this page (a jump, Back/Forward, a
    /// page turn). Settles the opening position even when the page equals the
    /// placeholder (a Go to page 0), so closing saves it.
    func navigate(to pageIndex: Int) {
        guard isDocumentLoaded, totalPages > 0 else { return }
        isOpenPositionSettled = true
        heldPlacement = nil
        pageDidChange(to: pageIndex)
    }

    // MARK: - Position trace (task 0242)

    /// Where the reader is, for a trace line.
    func traceSpot(page: Int? = nil) -> PositionTrace.Spot {
        PositionTrace.Spot(
            totalProgression: totalProgression, page: (page ?? currentPageIndex) + 1, pageCount: totalPages)
    }

    private func tracePageTurn(from previousPage: Int) {
        var from = traceSpot(page: previousPage)
        from.totalProgression = totalPages > 0 ? Double(previousPage) / Double(max(totalPages - 1, 1)) : nil
        PositionTrace.emit(PositionTrace.turnLine(
            source: PositionTrace.takeSource(), book: bookFingerprintKey, from: from, to: traceSpot(), settled: true))
    }

    func traceSnapshot(_ event: String) {
        guard isDocumentLoaded, totalPages > 0 else { return }
        PositionTrace.emit(PositionTrace.snapshotLine(event: event, book: bookFingerprintKey, spot: traceSpot()))
    }

    // MARK: - Locator Construction (internal for testing)

    /// Constructs a Locator for the current page position.
    func makeCurrentLocator() -> Locator {
        let progression = totalProgression

        return LocatorFactory.pdf(
            fingerprint: bookFingerprint,
            page: currentPageIndex,
            totalProgression: progression
        ) ?? Locator(
            bookFingerprint: bookFingerprint,
            href: nil, progression: nil, totalProgression: progression,
            cfi: nil, page: currentPageIndex,
            charOffsetUTF16: nil,
            charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil
        ).repairedForCanonicalization()   // #109 WI-2: repair (not recreate as
        // invalid) on a non-finite progression; persistence repairs again.
    }

    /// Task 0233: the locator of a highlight's own page. In continuous scroll two pages
    /// are visible, so the page in view (`makeCurrentLocator`) may not be the selection's.
    /// A non-PDF anchor, or a page outside the book, falls back to the current page.
    func makeLocator(for anchor: AnnotationAnchor) -> Locator {
        guard case .pdf(let page, _) = anchor, page >= 0,
              totalPages == 0 || page < totalPages else {
            return makeCurrentLocator()
        }
        let progression: Double? = totalPages > 0
            ? Double(page) / Double(max(totalPages - 1, 1))
            : nil
        return LocatorFactory.pdf(
            fingerprint: bookFingerprint,
            page: page,
            totalProgression: progression
        ) ?? makeCurrentLocator()
    }

    // MARK: - Private: Page Clamping

    private func clampPage(_ page: Int) -> Int {
        guard totalPages > 0 else { return 0 }
        return min(max(page, 0), totalPages - 1)
    }
}
