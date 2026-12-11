import Foundation
import Testing
import ReadiumShared
@testable import vreader

/// Task 0159: history for every jump, saved per book.
@MainActor
struct ReaderJumpHistoryTests {
    private func locator(_ href: String, progression: Double) -> ReadiumShared.Locator {
        .init(href: AnyURL(string: href)!, mediaType: .xhtml, locations: .init(progression: progression))
    }

    private func tempStore() -> ReaderJumpHistoryStore {
        ReaderJumpHistoryStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("JumpHistoryTests-\(UUID().uuidString)", isDirectory: true))
    }

    // MARK: Sources

    @Test func notificationCarriesTheJumpSource() {
        for source in [ReaderJumpSource.search, .annotation, .bookmark, .sync, .contents, .goToPage] {
            #expect(ReaderNavigationIntent.source(from: ReaderNavigationIntent.userInfo(source)) == source)
        }
        // Posts without a source (debug bridge, agent) still record, as `.other`.
        #expect(ReaderNavigationIntent.source(from: nil) == .other)
        #expect(ReaderNavigationIntent.source(from: [ReaderNavigationIntent.contentsKey: true]) == .contents)
        #expect(ReaderJumpSource.other.recordsHistory)
        #expect(!ReaderJumpSource.readAloud.recordsHistory)
        #expect(!ReaderJumpSource.restore.recordsHistory)
    }

    @Test func performanceOperationsKeepTheirNames() {
        #expect(ReaderJumpSource.search.performanceOperation == .search)
        #expect(ReaderJumpSource.annotation.performanceOperation == .annotation)
        #expect(ReaderJumpSource.bookmark.performanceOperation == .annotation)
        #expect(ReaderJumpSource.contents.performanceOperation == .contents)
    }

    @Test func syncJumpRecordsTheSpotItLeft() async {
        let router = ReadiumLinkHistoryRouter()
        let here = locator("a.xhtml", progression: 0.3)
        let there = locator("a.xhtml", progression: 0.9)
        #expect(await router.jump(from: here, to: there, source: .sync) { true })
        #expect(router.snapshot.back == [here])
    }

    @Test func failedJumpRecordsNothing() async {
        let router = ReadiumLinkHistoryRouter()
        #expect(!(await router.jump(
            from: locator("a.xhtml", progression: 0), to: locator("b.xhtml", progression: 0),
            source: .search) { false }))
        #expect(!router.canGoBack)
    }

    // MARK: Stacks

    @Test func samePlaceIsNotPushedTwice() {
        var history = ReadiumLinkHistory()
        let here = locator("a.xhtml", progression: 0.5)
        var sameWithText = here
        sameWithText.text = .init(highlight: "x")
        history.recordJump(from: here)
        history.recordJump(from: sameWithText)
        #expect(history.back.count == 1)
    }

    @Test func capsAtFiftyKeepingTheNewest() {
        var history = ReaderJumpHistory<Int>()
        (0..<60).forEach { history.recordJump(from: $0) }
        #expect(history.back == Array(10..<60))
        let restored = ReaderJumpHistory<Int>(back: Array(0..<70), forward: Array(0..<70))
        #expect(restored.back == Array(20..<70))
        #expect(restored.forward == Array(20..<70))
    }

    @Test func routerReportsChangesButNotLoads() async {
        let router = ReadiumLinkHistoryRouter()
        var seen: [Int] = []
        router.onChange = { seen.append($0.back.count) }
        let a = locator("a.xhtml", progression: 0), b = locator("b.xhtml", progression: 0)
        router.load(ReadiumLinkHistory(back: [a], forward: []))
        #expect(seen.isEmpty)
        #expect(router.canGoBack)
        _ = await router.jump(from: b, to: a, source: .annotation) { true }
        #expect(seen.last == 2)
        await router.move(.back, from: a, resourceExists: { _ in true }) { _ in true }
        #expect(seen.last == 1)
        router.cancelPending()
        #expect(router.canGoBack)
    }

    // MARK: Persistence

    @Test func storeRoundTripsAndBoundsWhatItReads() async {
        let store = tempStore()
        let a = locator("a.xhtml", progression: 0.25)
        let record = ReaderJumpHistoryRecord(
            back: [try! a.jsonString()], forward: [String(repeating: "x", count: 20_000)], last: "7")
        store.save(record, key: "book:1/2")
        let loaded = await store.load(key: "book:1/2")
        #expect(loaded?.back == record.back)
        #expect(loaded?.forward == [])  // oversized place dropped
        #expect(loaded?.last == "7")
        #expect(ReadiumEPUBHost.decodeHistoryPlace(loaded?.back.first ?? "") == a)
        #expect(await store.load(key: "other") == nil)
    }

    @Test func persisterSavesEveryChangeAndThePlaceOnFlush() async {
        let store = tempStore()
        let persister = ReaderJumpHistoryPersister<Int>(key: "k", store: store, encode: { String($0) })
        var history = ReaderJumpHistory<Int>()
        history.recordJump(from: 3)
        persister.historyChanged(history)
        #expect(await store.load(key: "k") == ReaderJumpHistoryRecord(back: ["3"], forward: [], last: nil))
        persister.noteLocation(9)
        #expect(await store.load(key: "k")?.last == nil)  // a page turn does not write
        persister.flush()
        #expect(await store.load(key: "k")?.last == "9")
    }

    @Test func reopeningAtTheSamePlaceRestoresStacksAsSaved() {
        let record = ReaderJumpHistoryRecord(back: ["1", "2"], forward: ["8"], last: "5")
        let history = ReaderJumpHistoryPersister<Int>.restored(record, openingAt: 5, openedFromSync: true) { Int($0) }
        #expect(history.back == [1, 2])
        #expect(history.forward == [8])
    }

    /// Review round 1 (P2): this device's own reading (page turns saved, the
    /// history's `last` not yet flushed) is not a remote move.
    @Test func reopeningElsewhereAfterOwnReadingAddsNothing() {
        let record = ReaderJumpHistoryRecord(back: ["1"], forward: ["8"], last: "5")
        let history = ReaderJumpHistoryPersister<Int>.restored(record, openingAt: 40, openedFromSync: false) { Int($0) }
        #expect(history.back == [1])
        #expect(history.forward == [8])
    }

    @Test func syncProvenanceIsRecognised() {
        #expect(PersistenceActor.isSyncDeviceId("shpindex:iPad"))
        #expect(PersistenceActor.isSyncDeviceId("shpindex-offer:iPad"))
        #expect(!PersistenceActor.isSyncDeviceId(ReaderContainerView.deviceId))
        #expect(!PersistenceActor.isSyncDeviceId(""))
    }

    /// Task 0159 §3: the book opened somewhere else (another device's
    /// position was adopted while it was closed): Back returns to this
    /// device's spot.
    @Test func reopeningElsewherePushesTheLastPlace() {
        let record = ReaderJumpHistoryRecord(back: ["1"], forward: ["8"], last: "5")
        let history = ReaderJumpHistoryPersister<Int>.restored(record, openingAt: 40, openedFromSync: true) { Int($0) }
        #expect(history.back == [1, 5])
        #expect(history.forward.isEmpty)
        #expect(ReaderJumpHistoryPersister<Int>.restored(nil, openingAt: 40, openedFromSync: true) { Int($0) }.isEmpty)
    }

    @Test func epubHistorySurvivesReopen() async throws {
        let store = tempStore()
        let a = locator("a.xhtml", progression: 0.1), b = locator("b.xhtml", progression: 0.6)
        let first = ReadiumLinkHistoryRouter()
        let persister = ReaderJumpHistoryPersister<ReadiumShared.Locator>(
            key: "epub", store: store, encode: ReadiumEPUBHost.encodeHistoryPlace)
        first.onChange = { persister.historyChanged($0) }
        _ = await first.jump(from: a, to: b, source: .search) { true }
        persister.noteLocation(b)
        persister.flush()

        let reopened = ReadiumLinkHistoryRouter()
        reopened.load(ReaderJumpHistoryPersister<ReadiumShared.Locator>.restored(
            await store.load(key: "epub"), openingAt: b, openedFromSync: false,
            decode: ReadiumEPUBHost.decodeHistoryPlace))
        var target: ReadiumShared.Locator?
        await reopened.move(.back, from: b, resourceExists: { _ in true }) { target = $0; return true }
        #expect(target == a)
    }

    // MARK: PDF

    @Test func pdfRecordsJumpsNotPageTurnsAndMovesBothWays() {
        let history = PDFJumpHistory()
        history.noteLocation(4)  // a page turn / scroll only notes the place
        #expect(!history.canGoBack)
        history.recordJump(from: 4, to: 4, source: .search)
        #expect(!history.canGoBack)
        history.recordJump(from: 4, to: 30, source: .readAloud)
        #expect(!history.canGoBack)
        history.recordJump(from: 4, to: 30, source: .search)
        history.recordJump(from: 30, to: 50, source: .scrubber)
        #expect(history.move(.back, from: 50, pageCount: 100) == 30)
        #expect(history.move(.back, from: 30, pageCount: 100) == 4)
        #expect(!history.canGoBack)
        #expect(history.move(.forward, from: 4, pageCount: 100) == 30)
        // Entries past the end (a replaced file) are dropped.
        #expect(history.move(.forward, from: 30, pageCount: 40) == nil)
        #expect(!history.canGoForward)
    }

    @Test func pdfHistorySurvivesReopen() async {
        let store = tempStore()
        let first = PDFJumpHistory()
        first.install(nil, key: "pdf", openingAt: 2, openedFromSync: false, store: store)
        first.recordJump(from: 2, to: 70, source: .annotation)
        first.noteLocation(70)
        first.flush()
        let reopened = PDFJumpHistory()
        reopened.install(await store.load(key: "pdf"), key: "pdf", openingAt: 70, openedFromSync: false, store: store)
        #expect(reopened.move(.back, from: 70, pageCount: 100) == 2)
    }

    /// Review round 1 (P2): a jump made while the history was loading is kept.
    @Test func pdfJumpBeforeInstallIsKept() async {
        let store = tempStore()
        store.save(ReaderJumpHistoryRecord(back: ["1"], forward: ["9"], last: "3"), key: "pdf-early")
        let history = PDFJumpHistory()
        history.recordJump(from: 3, to: 40, source: .search)
        history.install(await store.load(key: "pdf-early"), key: "pdf-early", openingAt: 3,
                        openedFromSync: false, store: store)
        #expect(history.history.back == [1, 3])
        #expect(!history.canGoForward)
        #expect(await store.load(key: "pdf-early")?.back == ["1", "3"])
    }

    /// Review round 1 (P2): an oversized file is rejected, not loaded.
    @Test func oversizedFileIsRejected() async throws {
        let store = tempStore()
        store.save(ReaderJumpHistoryRecord(), key: "big")
        await store.flushed()
        let url = try #require(store.directory?.appendingPathComponent("big-v1.json"))
        try Data(count: 4_000_001).write(to: url)
        #expect(await store.load(key: "big") == nil)
    }

    /// Review round 1 (P2): a target that differs only in title or text is
    /// the same place, so it neither records nor clears Forward.
    @Test func sameplaceJumpKeepsForward() async {
        let router = ReadiumLinkHistoryRouter()
        let a = locator("a.xhtml", progression: 0.2), b = locator("b.xhtml", progression: 0.5)
        _ = await router.jump(from: a, to: b, source: .search) { true }
        await router.move(.back, from: b, resourceExists: { _ in true }) { _ in true }
        #expect(router.canGoForward)
        var titled = a
        titled.title = "Chapter A"
        titled.text = .init(highlight: "hit")
        _ = await router.jump(from: a, to: titled, source: .search) { true }
        #expect(router.canGoForward)
        #expect(!router.canGoBack)
    }

    @Test func pdfLinkFollowedRecords() {
        let history = PDFJumpHistory()
        history.recordJump(from: 4, to: 12, source: .link)
        #expect(history.move(.back, from: 12, pageCount: 20) == 4)
    }
}
