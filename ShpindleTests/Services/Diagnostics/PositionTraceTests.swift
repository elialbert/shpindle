// Purpose: Task 0242 — the PositionTrace lines: a tap turn, a swipe turn, an unnamed turn,
// a background → foreground cycle, and the words field's formatting. They read the lines
// the trace emits (the same strings that go to the diagnostics log).

import Testing
import UIKit
import ReadiumShared
@testable import Shpindle

@MainActor
@Suite(.serialized)
struct PositionTraceTests {
    /// Collects the lines for one book (other suites may trace too).
    @MainActor final class Lines {
        var all: [String] = []
        private var waiter: (matching: @Sendable (String) -> Bool, resume: CheckedContinuation<String, Never>)?
        func add(_ line: String) {
            all.append(line)
            if let waiter, waiter.matching(line) {
                self.waiter = nil
                waiter.resume.resume(returning: line)
            }
        }
        /// The first line (already seen or yet to come) matching.
        func line(where matching: @escaping @Sendable (String) -> Bool) async -> String {
            if let seen = all.first(where: matching) { return seen }
            return await withCheckedContinuation { waiter = (matching, $0) }
        }
    }

    static let key = "epub:position-trace-0242:10"
    static let book = PositionTrace.shortBook(key)

    func fixture(words: String? = "It was the best of times, it was the worst") -> (ReadiumReaderCoordinator, Lines) {
        let lines = Lines()
        let book = Self.book
        PositionTrace.sink = { if $0.contains("book=\(book)") { lines.add($0) } }
        PositionTrace.appState = { "active" }
        PositionTrace.clearIntent()
        let coordinator = ReadiumReaderCoordinator(
            fingerprintKey: Self.key, readerToken: UUID(), highlightAdapter: ReadiumDecorationHighlightAdapter())
        coordinator.positionTraceBegin(restoring: nil)
        coordinator.positionTrace.settleDelay = .milliseconds(1)
        coordinator.positionTrace.wordsOverride = { words }
        coordinator.hasRevealedPage = true
        coordinator.positionTrace.shown = PositionTrace.Spot(
            href: "c1.xhtml", progression: 0.2, totalProgression: 0.1, top: "Call me Ishmael. Some years ago never mind")
        return (coordinator, lines)
    }

    func locator(_ progression: Double, total: Double, href: String = "c1.xhtml") -> ReadiumShared.Locator {
        ReadiumShared.Locator(
            href: RelativeURL(path: href)!, mediaType: .xhtml,
            locations: .init(progression: progression, totalProgression: total, position: 7))
    }

    @Test func tapTurnNamesZoneTouchAndWords() async {
        let (coordinator, lines) = fixture()
        defer { coordinator.positionTraceClose() }
        PositionTrace.noteTouch(x: 0.912, y: 0.5)
        PositionTrace.noteTap(forward: true)
        coordinator.positionTraceRelocated(locator(0.3, total: 0.15))
        let line = await lines.line { $0.hasPrefix("turn ") }
        #expect(line.contains("src=tap-next x=0.912 y=0.500"))
        #expect(line.contains("from.href=c1.xhtml from.prog=0.200000 from.total=0.100000 from.top=\"Call me Ishmael. Some years ago never mind\""))
        #expect(line.contains("to.href=c1.xhtml to.prog=0.300000 to.total=0.150000 to.top=\"It was the best of times, it was\""))
        #expect(line.hasSuffix("app=active"))
    }

    @Test func swipeTurnNamesDirectionAndVelocity() async {
        let (coordinator, lines) = fixture()
        defer { coordinator.positionTraceClose() }
        PositionTrace.noteIntent(.swipe(forward: false, velocity: 812))
        coordinator.positionTraceRelocated(locator(0.1, total: 0.05))
        let line = await lines.line { $0.hasPrefix("turn ") }
        #expect(line.contains("src=swipe-backward v=812"))
        #expect(line.contains("to.prog=0.100000"))
    }

    @Test func turnNobodyNamedIsUnknownWithAStackTag() async {
        let (coordinator, lines) = fixture()
        defer { coordinator.positionTraceClose() }
        coordinator.positionTraceRelocated(locator(0.4, total: 0.2))
        let line = await lines.line { $0.hasPrefix("turn ") }
        #expect(line.contains("src=unknown stack="))
        #expect(!line.contains("stack= "))
    }

    @Test func staleIntentIsNotReusedByTheNextTurn() async {
        let (coordinator, lines) = fixture()
        defer { coordinator.positionTraceClose() }
        PositionTrace.noteIntent(.selectionDrag)
        coordinator.positionTraceRelocated(locator(0.3, total: 0.15))
        coordinator.positionTraceRelocated(locator(0.5, total: 0.25))
        let second = await lines.line { $0.contains("to.prog=0.500000") }
        #expect(second.contains("src=unknown"))
        #expect(lines.all.first?.contains("src=selection-drag") == true)
    }

    @Test func nextTurnBeforeThePageSettlesLogsTheEarlierOneUnsettled() async {
        let (coordinator, lines) = fixture()
        defer { coordinator.positionTraceClose() }
        coordinator.positionTrace.settleDelay = .seconds(30)
        PositionTrace.noteIntent(.swipe(forward: true, velocity: 400))
        coordinator.positionTraceRelocated(locator(0.3, total: 0.15))
        PositionTrace.noteIntent(.swipe(forward: true, velocity: 500))
        coordinator.positionTraceRelocated(locator(0.5, total: 0.25))
        let first = await lines.line { $0.contains("to.prog=0.300000") }
        #expect(first.contains("to.top=\"-\""))
    }

    @Test func unnamedDriftWithTheSameWordsOnTopIsNotATurn() async {
        let (coordinator, lines) = fixture(words: "Call me Ishmael. Some years ago never mind")
        defer { coordinator.positionTraceClose() }
        coordinator.positionTraceRelocated(locator(0.19, total: 0.09))
        while coordinator.positionTrace.pending != nil { await Task.yield() }
        PositionTrace.noteTap(forward: true)
        coordinator.positionTraceRelocated(locator(0.3, total: 0.15))
        let line = await lines.line { $0.hasPrefix("turn ") }
        #expect(line.contains("src=tap-next"))
        #expect(lines.all.count == 1)
    }

    @Test func inputAfterTheTurnMakesItsWordsUntrusted() async {
        let (coordinator, lines) = fixture()
        defer { coordinator.positionTraceClose() }
        coordinator.positionTrace.settleDelay = .milliseconds(100)
        PositionTrace.noteTap(forward: true)
        coordinator.positionTraceRelocated(locator(0.3, total: 0.15))
        PositionTrace.noteIntent(.swipe(forward: false, velocity: 300))
        let line = await lines.line { $0.hasPrefix("turn ") }
        #expect(line.contains("src=tap-next"))
        #expect(line.contains("to.top=\"-\""))
    }

    @Test func pageCommandWithoutProducerIsNamedNotUnknown() async {
        let (coordinator, lines) = fixture()
        defer { coordinator.positionTraceClose() }
        PositionTrace.noteCommandTurn()
        PositionTrace.refreshIntentForDriverTurn()
        coordinator.positionTraceRelocated(locator(0.3, total: 0.15))
        let line = await lines.line { $0.hasPrefix("turn ") }
        #expect(line.contains("src=prog-pageCommand"))
    }

    @Test func driverTurnKeepsTheProducersIntentAndNamesAnOrphan() async {
        let (coordinator, lines) = fixture()
        defer { coordinator.positionTraceClose() }
        PositionTrace.noteIntent(.swipe(forward: true, velocity: 300))
        PositionTrace.noteCommandTurn()
        PositionTrace.refreshIntentForDriverTurn()
        coordinator.positionTraceRelocated(locator(0.3, total: 0.15))
        let swipe = await lines.line { $0.hasPrefix("turn ") }
        #expect(swipe.contains("src=swipe-forward v=300"))
        PositionTrace.clearIntent()
        PositionTrace.refreshIntentForDriverTurn()
        coordinator.positionTraceRelocated(locator(0.5, total: 0.25))
        let orphan = await lines.line { $0.contains("to.prog=0.500000") }
        #expect(orphan.contains("src=prog-pageTurnDriver"))
    }

    @Test func openSnapshotKeepsTheLandingWhenAnInputFollows() async {
        let (coordinator, lines) = fixture()
        defer { coordinator.positionTraceClose() }
        coordinator.positionTrace.settleDelay = .milliseconds(100)
        coordinator.positionTraceRelocated(locator(0.25, total: 0.12))
        coordinator.positionTraceRevealed()
        PositionTrace.noteTap(forward: true)
        coordinator.positionTraceRelocated(locator(0.4, total: 0.2))
        let line = await lines.line { $0.hasPrefix("snap ev=open") }
        #expect(line.contains("prog=0.250000"))
        #expect(line.contains("top=\"-\""))
    }

    @Test func closingBeforeTheLandingSettlesWritesItOnceAndNothingAfter() async {
        let (coordinator, lines) = fixture()
        coordinator.positionTrace.settleDelay = .seconds(30)
        coordinator.positionTraceRelocated(locator(0.25, total: 0.12))
        coordinator.positionTraceRevealed()
        coordinator.positionTraceClose()
        #expect(lines.all.filter { $0.hasPrefix("snap ev=open") }.count == 1)
        #expect(coordinator.positionTrace.landings.isEmpty)
        #expect(coordinator.positionTrace.landingTasks.isEmpty)
    }

    @Test func sameLocationAgainIsNotATurn() {
        let (coordinator, lines) = fixture()
        defer { coordinator.positionTraceClose() }
        coordinator.positionTraceRelocated(locator(0.2, total: 0.1))
        #expect(lines.all.isEmpty)
        #expect(coordinator.positionTrace.pending == nil)
    }

    @Test func probeTimeoutLogsAQuestionMark() async {
        let (coordinator, lines) = fixture(words: nil)
        defer { coordinator.positionTraceClose() }
        PositionTrace.noteTap(forward: false)
        coordinator.positionTraceRelocated(locator(0.1, total: 0.05))
        let line = await lines.line { $0.hasPrefix("turn ") }
        #expect(line.contains("src=tap-prev"))
        #expect(line.contains("to.top=\"?\""))
    }

    @Test func backgroundThenForegroundCycle() async {
        let (coordinator, lines) = fixture()
        defer { coordinator.positionTraceClose() }
        let saved = locator(0.3, total: 0.15)
        coordinator.lastDeliveredLocation = saved
        coordinator.positionTrace.shown = PositionTrace.Spot(
            href: "c1.xhtml", progression: 0.3, totalProgression: 0.15, top: "It was the best of times")
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        let background = await lines.line { $0.hasPrefix("snap ev=background") }
        #expect(background.contains("href=c1.xhtml prog=0.300000 total=0.150000 pos=7 top=\"It was the best of times\""))
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        let foreground = await lines.line { $0.hasPrefix("snap ev=foreground") }
        #expect(foreground.contains("prog=0.300000"))
        #expect(foreground.contains("top=\"It was the best of times, it was\""))
        #expect(foreground.hasSuffix("app=active"))
    }

    @Test func foregroundWithoutABackgroundSaysNothing() async {
        let (coordinator, lines) = fixture()
        defer { coordinator.positionTraceClose() }
        coordinator.lastDeliveredLocation = locator(0.3, total: 0.15)
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        await Task.yield()
        #expect(lines.all.isEmpty)
    }

    @Test func closeLogsTheSavedPosition() {
        let (coordinator, lines) = fixture()
        coordinator.lastDeliveredLocation = locator(0.3, total: 0.15)
        coordinator.positionTraceClose()
        #expect(lines.all.last?.hasPrefix("snap ev=close") == true)
        #expect(lines.all.last?.contains("prog=0.300000") == true)
        // Closed: a late background says nothing.
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        #expect(lines.all.count == 1)
    }

    @Test func wordsAreEightOnOneLineWithoutQuotes() {
        #expect(PositionTrace.words("  one two\nthree \"four\" five six seven eight nine ten") == "one two three 'four' five six seven eight")
        #expect(PositionTrace.words("   ") == nil)
        #expect(PositionTrace.words(nil) == nil)
    }

    @Test func pdfLinesCarryThePageNumber() {
        let from = PositionTrace.Spot(totalProgression: 0.0, page: 1, pageCount: 10)
        let to = PositionTrace.Spot(totalProgression: 1.0 / 9, page: 2, pageCount: 10)
        let line = PositionTrace.turnLine(
            source: .tap(forward: true, x: 0.9, y: 0.4), book: Self.key, from: from, to: to, settled: true, app: "active")
        #expect(line == "turn src=tap-next x=0.900 y=0.400 book=\(Self.book) fmt=pdf from.page=1 to.page=2 from.total=0.000000 to.total=0.111111 app=active")
        #expect(PositionTrace.snapshotLine(event: "close", book: Self.key, spot: to).contains("fmt=pdf page=2/10 total=0.111111"))
    }
}
