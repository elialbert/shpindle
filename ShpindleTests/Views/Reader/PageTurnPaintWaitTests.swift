// Purpose: Task 0206 — a page turn waits for its new page's frame within a
// chapter, not at all after a chapter-edge turn (Readium waited), and the old
// flat 34 ms only when nothing better is known.
//
// @coordinates-with PageTurnPaintWait.swift

import Testing
@testable import Shpindle

@Suite("Task 0206 — PageTurnPaintWait")
@MainActor
struct PageTurnPaintWaitTests {

    @MainActor private final class Sleeps {
        var durations: [Duration] = []
        func sleep(_ duration: Duration) async { durations.append(duration) }
    }

    private let sleeps = Sleeps()

    private func makeWait() -> PageTurnPaintWait {
        PageTurnPaintWait(sleep: { [sleeps] in await sleeps.sleep($0) })
    }

    @Test("An unprepared turn keeps the old flat wait")
    func unpreparedFallsBack() async {
        let wait = makeWait()
        await wait.wait()
        #expect(sleeps.durations == [PageTurnPaintWait.fallback])
    }

    @Test("A turn whose navigator already waited for the paint does not wait again")
    func paintedDoesNotWait() async {
        let wait = makeWait()
        wait.markPainted()
        await wait.wait()
        #expect(sleeps.durations.isEmpty)
    }

    @Test("A page that reports its frame ends the wait, with no flat sleep")
    func frameEndsTheWait() async {
        let wait = makeWait()
        var asked = 0
        wait.begin { asked += 1; return true }
        await wait.wait()
        #expect(asked == 1)
        #expect(sleeps.durations.isEmpty)
    }

    @Test("The frame wait starts at begin, before the turn asks to wait (it overlaps the ink probe)")
    func frameWaitStartsEarly() async {
        let wait = makeWait()
        var asked = false
        wait.begin { asked = true; return true }
        for _ in 0..<10 where !asked { await Task.yield() }
        #expect(asked)
        await wait.wait()
    }

    @Test("A page that cannot be asked falls back to the old flat wait")
    func unavailableFrameFallsBack() async {
        let wait = makeWait()
        wait.begin { false }
        await wait.wait()
        #expect(sleeps.durations == [PageTurnPaintWait.fallback])
    }

    @Test("Each preparation is used once")
    func preparationIsUsedOnce() async {
        let wait = makeWait()
        wait.markPainted()
        await wait.wait()
        await wait.wait()
        #expect(sleeps.durations == [PageTurnPaintWait.fallback])
    }

    @Test("A newer preparation replaces a frame wait still running")
    func newerPreparationWins() async {
        let wait = makeWait()
        wait.begin {
            // Never answers until cancelled, like a stuck page.
            while !Task.isCancelled { await Task.yield() }
            return false
        }
        wait.markPainted()
        await wait.wait()
        #expect(sleeps.durations.isEmpty)
    }
}
