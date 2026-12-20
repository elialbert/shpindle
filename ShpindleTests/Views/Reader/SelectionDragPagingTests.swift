// Purpose: Task 0239 — when a selection drag turns a paginated EPUB page: only
// in the outer margin zone, after a dwell, one whole page at a time, and never
// again once the finger leaves the zone until it dwells in one again.
//
// @coordinates-with: Readium/Sources/Navigator/EPUB/SelectionDragPaging.swift,
//   Readium/Sources/Navigator/EPUB/SelectionDragPager.swift

import CoreGraphics
import Testing
@_spi(ShpindleTesting) import ReadiumNavigator

@Suite("Selection drag paging (task 0239)")
struct SelectionDragPagingTests {
    /// An iPhone page: 402 pt wide, the text starting 24 pt in.
    private let width: CGFloat = 402
    private let settings = SelectionDragPaging.Settings()

    @Test func defaultsAreTheOwnerMayFlipValues() {
        #expect(settings.zoneWidth == 16)
        #expect(settings.dwell == 0.5)
        #expect(settings.repeatDelay == 0.7)
    }

    @Test func theTextEdgesAreADeadZone() {
        let paging = SelectionDragPaging()
        // The first and last words of a line start 24 pt from the edges.
        for x: CGFloat in [24, 30, 60, 201, 342, 372, 378] {
            #expect(paging.edge(atX: x, width: width) == nil, "x \(x)")
        }
        #expect(paging.edge(atX: 0, width: width) == .left)
        #expect(paging.edge(atX: 16, width: width) == .left)
        #expect(paging.edge(atX: 386, width: width) == .right)
        #expect(paging.edge(atX: 402, width: width) == .right)
    }

    @Test func aPageTooNarrowForZonesHasNone() {
        let paging = SelectionDragPaging()
        #expect(paging.edge(atX: 0, width: 60) == nil)
        #expect(paging.edge(atX: 0, width: 0) == nil)
    }

    @Test func aSelectionOnTheFirstWordOfALineNeverTurns() {
        var paging = SelectionDragPaging()
        #expect(paging.begin(x: 30, width: width, now: 0) == .none)
        #expect(paging.move(x: 25, width: width, now: 0.2) == .none)
        #expect(paging.tick(now: 5) == .none)
    }

    @Test func theZoneTurnsOnlyAfterTheDwell() {
        // Times a double holds exactly.
        var paging = SelectionDragPaging()
        _ = paging.begin(x: 200, width: width, now: 10)
        #expect(paging.move(x: 4, width: width, now: 10.25) == .wait(until: 10.75))
        // Moving inside the same zone keeps the original deadline.
        #expect(paging.move(x: 8, width: width, now: 10.5) == .wait(until: 10.75))
        #expect(paging.tick(now: 10.5) == .wait(until: 10.75))
        #expect(paging.tick(now: 10.75) == .turn(.left, next: 10.75 + 0.7))
    }

    @Test func aFingerThatStaysTurnsOneWholePageAtATime() {
        var paging = SelectionDragPaging()
        _ = paging.begin(x: 200, width: width, now: 0)
        _ = paging.move(x: 398, width: width, now: 0)
        #expect(paging.tick(now: 0.5) == .turn(.right, next: 1.2))
        // An early tick does not turn again.
        #expect(paging.tick(now: 0.9) == .wait(until: 1.2))
        #expect(paging.tick(now: 1.2) == .turn(.right, next: 1.9))
    }

    @Test func backingOutOfTheZoneLocksThePage() {
        var paging = SelectionDragPaging()
        _ = paging.begin(x: 200, width: width, now: 0)
        _ = paging.move(x: 398, width: width, now: 0)
        #expect(paging.tick(now: 0.5) == .turn(.right, next: 1.2))
        // Back across the page: no turn either way, however long it waits.
        #expect(paging.move(x: 300, width: width, now: 0.6) == .none)
        #expect(paging.move(x: 30, width: width, now: 0.8) == .none)
        #expect(paging.tick(now: 1.2) == .none)
        #expect(paging.tick(now: 9) == .none)
    }

    @Test func aBriefPassThroughAZoneNeverTurns() {
        var paging = SelectionDragPaging()
        _ = paging.begin(x: 200, width: width, now: 0)
        _ = paging.move(x: 5, width: width, now: 0)
        _ = paging.move(x: 40, width: width, now: 0.3)
        #expect(paging.tick(now: 0.5) == .none)
    }

    @Test func reenteringAZoneWaitsTheWholeDwellAgain() {
        var paging = SelectionDragPaging()
        _ = paging.begin(x: 200, width: width, now: 0)
        _ = paging.move(x: 5, width: width, now: 0)
        #expect(paging.tick(now: 0.5) == .turn(.left, next: 1.2))
        _ = paging.move(x: 100, width: width, now: 0.6)
        #expect(paging.move(x: 5, width: width, now: 2) == .wait(until: 2.5))
        #expect(paging.tick(now: 2.4) == .wait(until: 2.5))
        #expect(paging.tick(now: 2.5) == .turn(.left, next: 3.2))
    }

    @Test func crossingToTheOtherZoneRestartsTheDwell() {
        var paging = SelectionDragPaging()
        _ = paging.begin(x: 200, width: width, now: 0)
        _ = paging.move(x: 5, width: width, now: 0)
        #expect(paging.move(x: 399, width: width, now: 0.4) == .wait(until: 0.9))
        #expect(paging.tick(now: 0.5) == .wait(until: 0.9))
        #expect(paging.tick(now: 0.9) == .turn(.right, next: 1.6))
    }

    @Test func aDragThatStartsInAZoneWaitsFromItsStart() {
        // The long press that made the selection took time in the zone too;
        // that does not count.
        var paging = SelectionDragPaging()
        #expect(paging.begin(x: 6, width: width, now: 3) == .wait(until: 3.5))
        #expect(paging.tick(now: 3.2) == .wait(until: 3.5))
        #expect(paging.tick(now: 3.5) == .turn(.left, next: 4.2))
    }

    @Test func endingTheDragDropsThePendingTurn() {
        var paging = SelectionDragPaging()
        _ = paging.begin(x: 5, width: width, now: 0)
        paging.end()
        #expect(!paging.isActive)
        #expect(paging.tick(now: 1) == .none)
        #expect(paging.move(x: 5, width: width, now: 1) == .none)
    }

    @Test func settingsCanBeFlipped() {
        var paging = SelectionDragPaging(settings: .init(zoneWidth: 30, dwell: 1, repeatDelay: 2))
        #expect(paging.edge(atX: 28, width: width) == .left)
        _ = paging.begin(x: 28, width: width, now: 0)
        #expect(paging.tick(now: 1) == .turn(.left, next: 3))
    }
}
