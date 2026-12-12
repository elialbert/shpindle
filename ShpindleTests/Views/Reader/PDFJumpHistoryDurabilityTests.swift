import Foundation
import SwiftData
import Testing
@testable import Shpindle

/// Task 0160: PDF history never loses a jump made while the book opens, and
/// the open never undoes the reader's own navigation.
@MainActor
struct PDFJumpHistoryDurabilityTests {
    private let fingerprint = DocumentFingerprint(
        contentSHA256: String(repeating: "e", count: 64), fileByteCount: 10, format: .pdf)

    private func tempStore() -> ReaderJumpHistoryStore {
        ReaderJumpHistoryStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("PDFJumpHistoryDurability-\(UUID().uuidString)", isDirectory: true))
    }

    private func page(_ index: Int) -> Shpindle.Locator {
        Shpindle.Locator(
            bookFingerprint: fingerprint, href: nil, progression: nil, totalProgression: nil, cfi: nil,
            page: index, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil)
    }

    private func opening(record: ReaderJumpHistoryRecord?, page index: Int?, sync: Bool = false) -> PDFOpening {
        PDFOpening(record: record, position: .init(locator: index.map(page), cameFromSync: sync))
    }

    /// A load the test releases by hand: the saved place is "still loading".
    private final class Gate: Sendable {
        let stream: AsyncStream<Void>
        let continuation: AsyncStream<Void>.Continuation
        init() { (stream, continuation) = AsyncStream<Void>.makeStream() }
        func wait() async { for await _ in stream { return } }
        func open() { continuation.yield(); continuation.finish() }
    }

    // MARK: 1. Closing before install

    @Test func closeBeforeInstallSavesEarlyJumps() async {
        let store = tempStore()
        store.save(ReaderJumpHistoryRecord(back: ["1"], forward: ["9"], last: "25"), key: "close-early")
        let gate = Gate()
        let saved = opening(record: ReaderJumpHistoryRecord(back: ["1"], forward: ["9"], last: "25"), page: 25)
        let history = PDFJumpHistory()
        let session = history.beginSession(key: "close-early", store: store) {
            await gate.wait()
            return saved
        }
        // A search result and a Go while the saved place loads.
        history.recordJump(from: nil, to: 60, source: .search)
        history.recordJump(from: nil, to: 80, source: .goToPage)
        let pending = history.endSession()
        #expect(pending != nil)
        gate.open()
        await pending?.value
        // The open finishing late must not install a closed reader.
        history.install(saved.record, key: "close-early", openingAt: 25, openedFromSync: false,
                        session: session, store: store)
        await store.flushed()
        let record = await store.load(key: "close-early")
        #expect(record?.back == ["1", "25", "60"])
        #expect(record?.forward == [])
        #expect(record?.last == "80")
    }

    /// Closed, then reopened before the first open's load finished: the
    /// reopen reads the history only after the early jumps are saved.
    @Test func closeThenReopenRestoresBackToTheSavedPage() async {
        let store = tempStore()
        let gate = Gate()
        let saved = opening(record: nil, page: 12)
        let first = PDFJumpHistory()
        first.beginSession(key: "reopen-saved", store: store) {
            await gate.wait()
            return saved
        }
        first.recordJump(from: nil, to: 70, source: .sync)
        let pending = first.endSession()

        let reopened = PDFJumpHistory()
        let session = reopened.beginSession(key: "reopen-saved", store: store) {
            PDFOpening(record: await store.load(key: "reopen-saved"), position: .init(locator: nil))
        }
        gate.open()
        await pending?.value
        let loaded = await reopened.openingLoad?.value
        #expect(loaded?.record?.back == ["12"])
        reopened.install(loaded?.record, key: "reopen-saved", openingAt: 70, openedFromSync: false,
                         session: session, store: store)
        #expect(reopened.move(.back, from: 70, pageCount: 100) == 12)
    }

    /// Going to the background before install saves too, and the install
    /// that follows neither loses nor repeats those jumps.
    @Test func backgroundBeforeInstallSavesThenInstallKeepsOneCopy() async {
        let store = tempStore()
        let gate = Gate()
        let saved = opening(record: ReaderJumpHistoryRecord(back: ["2"]), page: 30)
        let history = PDFJumpHistory()
        let session = history.beginSession(key: "background", store: store) {
            await gate.wait()
            return saved
        }
        history.recordJump(from: nil, to: 50, source: .search)
        let pending = history.flush()
        gate.open()
        await pending?.value
        await store.flushed()
        #expect(await store.load(key: "background")?.back == ["2", "30"])
        history.install(saved.record, key: "background", openingAt: 30, openedFromSync: false,
                        session: session, store: store)
        #expect(history.history.back == [2, 30])
        await store.flushed()
        #expect(await store.load(key: "background")?.back == ["2", "30"])
        history.recordJump(from: 50, to: 90, source: .search)
        await store.flushed()
        #expect(await store.load(key: "background")?.back == ["2", "30", "50"])
    }

    @Test func closeWithoutEarlyJumpsWritesNothing() async {
        let store = tempStore()
        let history = PDFJumpHistory()
        history.beginSession(key: "quiet", store: store) { PDFOpening() }
        #expect(history.endSession() == nil)
        await store.flushed()
        #expect(await store.load(key: "quiet") == nil)
    }

    // MARK: 2. One snapshot

    /// The page shown and the history's provenance come from the same read:
    /// the view model applies the snapshot's position, not a second load.
    @Test func openingPositionComesFromTheSnapshot() async throws {
        let container = try ModelContainer(
            for: Schema(SchemaV16.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let persistence = PersistenceActor(modelContainer: container)
        _ = try await persistence.insertBook(BookRecord(
            fingerprintKey: fingerprint.canonicalKey, title: "Snapshot", author: nil, coverImagePath: nil,
            fingerprint: fingerprint, provenance: PersistenceTestHelper.makeProvenance(), addedAt: Date()))
        try await persistence.savePosition(
            bookFingerprintKey: fingerprint.canonicalKey, locator: page(44), deviceId: "shpindex:iPad")
        let opening = await PDFReaderContainerView.loadOpening(
            key: fingerprint.canonicalKey, persistence: persistence) { nil }
        #expect(opening.position.locator?.page == 44)
        #expect(opening.position.cameFromSync)

        // A store that would answer differently is not asked.
        let positionStore = MockPositionStore()
        await positionStore.seed(bookFingerprintKey: fingerprint.canonicalKey, locator: page(3))
        let vm = PDFReaderViewModel(bookFingerprint: fingerprint, positionStore: positionStore, deviceId: "t")
        vm.documentDidLoad(totalPages: 100)
        #expect(vm.restorePosition(from: opening.position.locator) == 44)
        #expect(vm.currentPageIndex == 44)
    }

    @Test func openingWithoutStoreFallsBackToThePositionStore() async {
        let opening = await PDFReaderContainerView.loadOpening(key: "none", persistence: nil) {
            Shpindle.Locator(
                bookFingerprint: DocumentFingerprint(contentSHA256: String(repeating: "e", count: 64),
                                                     fileByteCount: 10, format: .pdf),
                href: nil, progression: nil, totalProgression: nil, cfi: nil, page: 7,
                charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
                textQuote: nil, textContextBefore: nil, textContextAfter: nil)
        }
        #expect(opening.position.locator?.page == 7)
        #expect(!opening.position.cameFromSync)
    }

    // MARK: 3. The deadline does not make page 0 an origin

    @Test func jumpsBeforeTheOpeningIsKnownLeaveFromIt() {
        let store = tempStore()
        let history = PDFJumpHistory()
        let session = history.beginSession(key: "deadline", store: store) { PDFOpening() }
        // The deadline revealed page 0 with empty highlights; the saved
        // place has not been read.
        #expect(history.jumpOrigin(currentPage: 0) == nil)
        history.recordJump(from: history.jumpOrigin(currentPage: 0), to: 60, source: .goToPage)
        history.install(nil, key: "deadline", openingAt: 35, openedFromSync: false,
                        location: nil, readerMoved: true, session: session, store: store)
        #expect(history.history.back == [35])
        #expect(history.jumpOrigin(currentPage: 60) == 60)
        history.endSession()
        #expect(history.jumpOrigin(currentPage: 60) == nil)
    }

    // MARK: 4. The final reveal never reverses navigation

    @Test func navigationBeforeTheDeadlineKeepsTheReaderWhereTheyWent() {
        let history = PDFJumpHistory()
        #expect(!history.readerMoved(earlyRevealPage: nil, currentPage: 0))
        // Deadline showed page 0 and the reader is still there.
        #expect(!history.readerMoved(earlyRevealPage: 0, currentPage: 0))
        // Scrolled after the deadline reveal.
        #expect(history.readerMoved(earlyRevealPage: 0, currentPage: 2))
        // A Go before the deadline (nothing revealed yet), even to page 0.
        history.noteNavigation()
        #expect(history.readerMoved(earlyRevealPage: nil, currentPage: 0))

        let vm = PDFReaderViewModel(bookFingerprint: fingerprint, positionStore: MockPositionStore(), deviceId: "t")
        vm.documentDidLoad(totalPages: 100)
        // PDFKit re-reporting page 0 did not settle the position; the reader's Go did.
        #expect(vm.restorePosition(from: page(40), readerMoved: true) == nil)
        #expect(vm.currentPageIndex == 0)
        #expect(vm.isOpenPositionSettled)
        #expect(vm.restorePosition(from: page(40)) == nil)
    }

    @Test func historyMovesCountAsNavigation() {
        let history = PDFJumpHistory()
        history.recordJump(from: 3, to: 9, source: .search)
        #expect(history.navigations == 0)
        #expect(history.move(.back, from: 9, pageCount: 20) == 3)
        #expect(history.readerMoved(earlyRevealPage: nil, currentPage: 3))
    }

    /// A reader who moved before the saved place was read (a link on the
    /// page the deadline showed) keeps the saved place on Back.
    @Test func readerWhoMovedKeepsTheSavedPlaceOnBack() async {
        let store = tempStore()
        let history = PDFJumpHistory()
        let session = history.beginSession(key: "moved", store: store) { PDFOpening() }
        history.noteNavigation()
        history.recordJump(from: 0, to: 3, source: .link)
        history.install(ReaderJumpHistoryRecord(back: ["8"]), key: "moved", openingAt: 50,
                        openedFromSync: false, readerMoved: true, session: session, store: store)
        #expect(history.history.back == [8, 50, 0])
        await store.flushed()
        #expect(await store.load(key: "moved")?.last == "3")
    }

    // MARK: 5. Dragging after touching a link

    @Test func linkTouchThatDragsRecordsNothing() {
        var tracker = PDFLinkTracker()
        tracker.linkTouched(onPage: 0, at: 10)
        tracker.gestureBegan()  // the touch became a scroll
        #expect(tracker.pageChanged(to: 1, at: 10.4) == nil)
        #expect(!tracker.suppressesTap(at: 10.5))
        // A later tap on the link still records.
        tracker.linkTouched(onPage: 1, at: 20)
        #expect(tracker.pageChanged(to: 3, at: 20.1) == PDFLinkJump(fromPage: 1, toPage: 3))
    }

    // MARK: Review round 1 (PR #169)

    /// P1: the restored page is synced before the reveal, while highlights
    /// still load. The navigator must know the page count by then, or the
    /// page clamps to 0 and Next goes to page 1.
    @Test func restoredPageThenDelayedHighlightsThenPageTurn() {
        let navigator = PDFPageNavigator()
        navigator.syncCurrentPage(35, totalPages: 100)  // placed at install
        navigator.syncCurrentPage(35, totalPages: 100)  // the page observation, highlights still loading
        navigator.totalPages = 100                       // the late reveal
        #expect(navigator.currentPage == 35)
        navigator.nextPage()
        #expect(navigator.currentPage == 36)
    }

    /// P2: early jumps after Back (or a link, or scrolling) leave from where
    /// the reader is, not from the previous jump's target.
    @Test func earlyJumpsAfterBackLeaveFromTheReadersPage() {
        let store = tempStore()
        let history = PDFJumpHistory()
        let session = history.beginSession(key: "early-back", store: store) { PDFOpening() }
        history.recordJump(from: nil, to: 60, source: .goToPage)
        history.recordJump(from: nil, to: 80, source: .goToPage)
        #expect(history.move(.back, from: 0, pageCount: 100) == 60)  // the reader's page is still the placeholder 0
        history.recordJump(from: nil, to: 90, source: .goToPage)
        history.install(nil, key: "early-back", openingAt: 25, openedFromSync: false,
                        readerMoved: true, session: session, store: store)
        #expect(history.history.back == [25, 60])

        // A followed link, then scrolling, then a Go.
        let other = PDFJumpHistory()
        let otherSession = other.beginSession(key: "early-link", store: store) { PDFOpening() }
        other.recordJump(from: 0, to: 3, source: .link)
        other.noteLocation(5)
        other.recordJump(from: nil, to: 40, source: .search)
        other.install(nil, key: "early-link", openingAt: 25, openedFromSync: false,
                      readerMoved: true, session: otherSession, store: store)
        #expect(other.history.back == [25, 0, 5])
    }

    /// P3: an early Go to page 0 (the placeholder page) settles the position,
    /// so closing saves it rather than leaving the old saved page.
    @Test func earlyGoToPlaceholderPageIsSavedOnClose() async {
        let positionStore = MockPositionStore()
        await positionStore.seed(bookFingerprintKey: fingerprint.canonicalKey, locator: page(25))
        let vm = PDFReaderViewModel(bookFingerprint: fingerprint, positionStore: positionStore, deviceId: "t")
        vm.documentDidLoad(totalPages: 100)
        vm.pageDidChange(to: 0)  // PDFKit re-reporting page 0 is not the reader moving
        #expect(!vm.isOpenPositionSettled)
        vm.navigate(to: 0)  // the reader's Go to page 1
        #expect(vm.isOpenPositionSettled)
        await vm.close()
        #expect(await positionStore.position(forKey: fingerprint.canonicalKey)?.page == 0)
    }

    /// P4: a flush after close (a background notification racing the
    /// disappearance) saves nothing, and never replays installed history as
    /// early jumps.
    @Test func flushAfterCloseDoesNotReplayInstalledHistory() async {
        let store = tempStore()
        let saved = opening(record: ReaderJumpHistoryRecord(back: ["2"], forward: [], last: "30"), page: 30)
        let history = PDFJumpHistory()
        let session = history.beginSession(key: "closed", store: store) { saved }
        _ = await history.openingLoad?.value
        history.install(saved.record, key: "closed", openingAt: 30, openedFromSync: false,
                        session: session, store: store)
        #expect(history.endSession() == nil)
        #expect(history.flush() == nil)
        #expect(history.endSession() == nil)
        await store.flushed()
        #expect(await store.load(key: "closed")?.back == ["2"])
        // Nor does a closed history install.
        history.install(saved.record, key: "closed", openingAt: 30, openedFromSync: false, store: store)
        #expect(!history.isOpeningKnown)
    }

    // MARK: Task 0165 (PR #169 round 2)

    /// A position store whose writes wait until the test opens `gate`.
    private actor GatedPositionStore: ReadingPositionPersisting {
        let inner = MockPositionStore()
        let gate: Gate
        init(gate: Gate) { self.gate = gate }
        func loadPosition(bookFingerprintKey: String) async throws -> Shpindle.Locator? {
            try await inner.loadPosition(bookFingerprintKey: bookFingerprintKey)
        }
        func savePosition(bookFingerprintKey: String, locator: Shpindle.Locator, deviceId: String) async throws {
            await gate.wait()
            try await inner.savePosition(bookFingerprintKey: bookFingerprintKey, locator: locator, deviceId: deviceId)
        }
        func updateLastOpened(bookFingerprintKey: String, date: Date) async throws {}
    }

    /// 1. Previous on the first page, before the saved place is read, does not
    /// move: it is not navigation. Closing then keeps the saved page, and the
    /// late open still restores it.
    @Test func boundaryTurnBeforeRestoreIsNotNavigation() async {
        let key = fingerprint.canonicalKey
        let positionStore = MockPositionStore()
        await positionStore.seed(bookFingerprintKey: key, locator: page(25))
        let vm = PDFReaderViewModel(bookFingerprint: fingerprint, positionStore: positionStore, deviceId: "t")
        vm.documentDidLoad(totalPages: 100)
        let history = PDFJumpHistory()
        let gate = Gate()
        history.beginSession(key: "boundary-\(UUID())", store: tempStore()) {
            await gate.wait()
            return PDFOpening(position: .init(locator: await vm.loadSavedLocator()))
        }
        let navigator = PDFPageNavigator()
        let turned = PDFReaderContainerView.turnPage(
            navigator: navigator, viewModel: vm, history: history) { $0.previousPage() }
        #expect(turned == nil)
        #expect(!history.readerMoved(earlyRevealPage: nil, currentPage: vm.currentPageIndex))
        #expect(!vm.isOpenPositionSettled)
        // Closed at once: the saved page stays.
        await history.endSession { await vm.close() }?.value
        #expect(await positionStore.position(forKey: key)?.page == 25)

        // Next on the last page is no move either; a real turn is.
        let last = PDFPageNavigator()
        last.syncCurrentPage(99, totalPages: 100)
        let other = PDFJumpHistory()
        #expect(PDFReaderContainerView.turnPage(
            navigator: last, viewModel: vm, history: other) { $0.nextPage() } == nil)
        #expect(other.navigations == 0)
        #expect(PDFReaderContainerView.turnPage(
            navigator: last, viewModel: vm, history: other) { $0.previousPage() } == 98)
        #expect(other.navigations == 1)
        gate.open()
    }

    /// 1 (restore side): after a boundary turn the late open still places
    /// the reader on the saved page.
    @Test func boundaryTurnThenDelayedRestorePlacesTheSavedPage() {
        let vm = PDFReaderViewModel(bookFingerprint: fingerprint, positionStore: MockPositionStore(), deviceId: "t")
        vm.documentDidLoad(totalPages: 100)
        let history = PDFJumpHistory()
        _ = PDFReaderContainerView.turnPage(
            navigator: PDFPageNavigator(), viewModel: vm, history: history) { $0.previousPage() }
        let moved = history.readerMoved(earlyRevealPage: nil, currentPage: vm.currentPageIndex)
        #expect(vm.restorePosition(from: page(25), readerMoved: moved) == 25)
    }

    /// 2. Closed, then reopened while the closed reader's position save is
    /// still landing: the reopen reads the saved place only after it lands.
    @Test func reopenWaitsForThePreviousReadersPositionSave() async {
        let key = "reopen-position-\(UUID())"
        let store = tempStore()
        let writeGate = Gate()
        let positionStore = GatedPositionStore(gate: writeGate)
        await positionStore.inner.seed(bookFingerprintKey: fingerprint.canonicalKey, locator: page(25))
        let vm = PDFReaderViewModel(
            bookFingerprint: fingerprint, positionStore: positionStore, deviceId: "t", positionSaveDebounceNs: 0)
        vm.documentDidLoad(totalPages: 100)
        let first = PDFJumpHistory()
        let session = first.beginSession(key: key, store: store) {
            PDFOpening(position: .init(locator: await vm.loadSavedLocator()))
        }
        let opened = await first.openingLoad?.value
        #expect(vm.restorePosition(from: opened?.position.locator) == 25)
        first.install(nil, key: key, openingAt: 25, openedFromSync: false, session: session, store: store)
        vm.navigate(to: 70)
        let closed = first.endSession { await vm.close() }
        #expect(closed != nil)

        let reopened = PDFJumpHistory()
        let bookKey = fingerprint.canonicalKey
        reopened.beginSession(key: key, store: store) {
            PDFOpening(position: .init(locator: try? await positionStore.loadPosition(bookFingerprintKey: bookKey)))
        }
        writeGate.open()
        let loaded = await reopened.openingLoad?.value
        #expect(loaded?.position.locator?.page == 70)
        await closed?.value
    }

    /// 3. An open's read of the saved place, delayed behind an earlier
    /// session's save, does not read this reader's own write: the departure
    /// page stays the saved one and goes on Back.
    @Test func delayedSnapshotDoesNotReadItsOwnPositionWrite() async {
        let key = "own-write-\(UUID())"
        let store = tempStore()
        let positionStore = MockPositionStore()
        await positionStore.seed(bookFingerprintKey: fingerprint.canonicalKey, locator: page(25))

        // An earlier reader of the book closed with a save still pending.
        let priorGate = Gate()
        let prior = PDFJumpHistory()
        prior.beginSession(key: key, store: store) {
            await priorGate.wait()
            return PDFOpening()
        }
        prior.recordJump(from: nil, to: 5, source: .search)
        let priorSave = prior.endSession()
        #expect(priorSave != nil)

        let vm = PDFReaderViewModel(
            bookFingerprint: fingerprint, positionStore: positionStore, deviceId: "t", positionSaveDebounceNs: 0)
        vm.documentDidLoad(totalPages: 100)
        let history = PDFJumpHistory()
        let session = history.beginSession(key: key, store: store) {
            PDFOpening(position: .init(locator: await vm.loadSavedLocator()))
        }
        guard let load = history.openingLoad else { Issue.record("no open"); return }
        vm.holdPositionWrites(until: Task { _ = await load.value })

        // A Go while the saved place loads, saved at once (going to the background).
        history.recordJump(from: history.jumpOrigin(currentPage: 0), to: 60, source: .goToPage)
        vm.navigate(to: 60)
        let backgroundSave = Task { await vm.onBackground() }
        for _ in 0..<20 { await Task.yield() }
        #expect(await positionStore.position(forKey: fingerprint.canonicalKey)?.page == 25)

        priorGate.open()
        let opening = await load.value
        #expect(opening.position.locator?.page == 25)
        let moved = history.readerMoved(earlyRevealPage: nil, currentPage: vm.currentPageIndex)
        #expect(vm.restorePosition(from: opening.position.locator, readerMoved: moved) == nil)
        history.install(opening.record, key: key, openingAt: opening.position.locator?.page,
                        openedFromSync: false, readerMoved: moved, session: session, store: store)
        #expect(history.history.back.last == 25)
        await backgroundSave.value
        #expect(await positionStore.position(forKey: fingerprint.canonicalKey)?.page == 60)
    }

    /// 3 (order): writes held behind the open's read land in call order.
    @Test func heldPositionWritesLandInOrder() async {
        let positionStore = MockPositionStore()
        let vm = PDFReaderViewModel(
            bookFingerprint: fingerprint, positionStore: positionStore, deviceId: "t", positionSaveDebounceNs: 0)
        vm.documentDidLoad(totalPages: 100)
        let gate = Gate()
        vm.holdPositionWrites(until: Task { await gate.wait() })
        vm.navigate(to: 10)
        let first = Task { await vm.onBackground() }
        for _ in 0..<5 { await Task.yield() }
        vm.navigate(to: 20)
        let second = Task { await vm.close() }
        for _ in 0..<5 { await Task.yield() }
        #expect(await positionStore.position(forKey: fingerprint.canonicalKey) == nil)
        gate.open()
        await first.value
        await second.value
        #expect(await positionStore.position(forKey: fingerprint.canonicalKey)?.page == 20)
    }

    // MARK: 4. PDFKit's first-layout page after the open placed the saved page

    /// Found here (pre-existing): PDFKit reported page 0 after the open
    /// placed page 25; the settled view model took it, the reader saw page 1
    /// and closing saved it. The report is sent back to the placed page.
    @Test func pdfKitFirstLayoutReportDoesNotMoveThePlacedPage() async {
        let key = fingerprint.canonicalKey
        let positionStore = MockPositionStore()
        await positionStore.seed(bookFingerprintKey: key, locator: page(25))
        let vm = PDFReaderViewModel(bookFingerprint: fingerprint, positionStore: positionStore, deviceId: "t")
        vm.documentDidLoad(totalPages: 100)
        #expect(vm.restorePosition(from: page(25)) == 25)
        #expect(vm.pageDidChange(to: 0) == 25)
        #expect(vm.currentPageIndex == 25)
        #expect(vm.heldPlacementPage == 25)
        // PDFKit reaches the placed page, then resets to its first page
        // again (seen on the simulator): still sent back.
        #expect(vm.pageDidChange(to: 25) == nil)
        #expect(vm.pageDidChange(to: 0) == 25)
        #expect(vm.currentPageIndex == 25)
        // The reader scrolls: from then on PDFKit's reports are theirs.
        vm.readerMovedPage()
        #expect(vm.pageDidChange(to: 26) == nil)
        #expect(vm.currentPageIndex == 26)

        // Closed while PDFKit still reported page 0: the saved page stays.
        let other = PDFReaderViewModel(bookFingerprint: fingerprint, positionStore: positionStore, deviceId: "t")
        other.documentDidLoad(totalPages: 100)
        _ = other.restorePosition(from: page(40))
        _ = other.pageDidChange(to: 0)
        await other.close()
        #expect(await positionStore.position(forKey: key)?.page == 40)
    }

    /// The hold never yanks a reader who moved: a scroll, pinch or link, or
    /// a jump/turn releases it, and so do PDFKit insisting on another page
    /// and the time limit.
    @Test func placementHoldEndsAtTheReadersFirstMove() {
        let vm = PDFReaderViewModel(bookFingerprint: fingerprint, positionStore: MockPositionStore(), deviceId: "t")
        vm.documentDidLoad(totalPages: 100)
        _ = vm.restorePosition(from: page(25))
        vm.readerMovedPage()
        #expect(vm.pageDidChange(to: 3) == nil)
        #expect(vm.currentPageIndex == 3)

        let jumped = PDFReaderViewModel(bookFingerprint: fingerprint, positionStore: MockPositionStore(), deviceId: "t")
        jumped.documentDidLoad(totalPages: 100)
        _ = jumped.restorePosition(from: page(25))
        jumped.navigate(to: 60)
        #expect(jumped.heldPlacementPage == nil)
        #expect(jumped.currentPageIndex == 60)

        let stubborn = PDFReaderViewModel(bookFingerprint: fingerprint, positionStore: MockPositionStore(), deviceId: "t")
        stubborn.documentDidLoad(totalPages: 100)
        _ = stubborn.restorePosition(from: page(25))
        for _ in 0..<PDFReaderViewModel.maxPlacementCorrections {
            #expect(stubborn.pageDidChange(to: 0) == 25)
        }
        #expect(stubborn.pageDidChange(to: 0) == nil)
        #expect(stubborn.currentPageIndex == 0)

        // The hold is short: a move it could not see is not undone later.
        let late = PDFReaderViewModel(bookFingerprint: fingerprint, positionStore: MockPositionStore(), deviceId: "t")
        late.placementHold = .zero
        late.documentDidLoad(totalPages: 100)
        _ = late.restorePosition(from: page(25))
        #expect(late.heldPlacementPage == nil)
        #expect(late.pageDidChange(to: 7) == nil)
        #expect(late.currentPageIndex == 7)

        // No saved page: nothing is held.
        let fresh = PDFReaderViewModel(bookFingerprint: fingerprint, positionStore: MockPositionStore(), deviceId: "t")
        fresh.documentDidLoad(totalPages: 100)
        #expect(fresh.restorePosition(from: nil) == nil)
        #expect(fresh.heldPlacementPage == nil)
    }
}
