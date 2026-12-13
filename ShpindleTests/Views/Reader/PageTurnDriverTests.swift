// Purpose: Tests for PageTurnDriver — every requested turn happens, in order,
// without waiting for the previous animation; abandoned drags turn back.
//
// @coordinates-with PageTurnDriver.swift

import Testing
import UIKit
@testable import Shpindle

@Suite("PageTurnDriver")
@MainActor
struct PageTurnDriverTests {

    /// Parks the first caller after `close()` until `open()`.
    @MainActor private final class Gate {
        private var closed = false
        private var parked: CheckedContinuation<Void, Never>?
        var isHolding: Bool { parked != nil }
        func close() { closed = true }
        func pass() async {
            guard closed else { return }
            closed = false
            await withCheckedContinuation { parked = $0 }
        }
        func open() {
            closed = false
            parked?.resume()
            parked = nil
        }
        func waitUntilHolding() async {
            while !isHolding { await Task.yield() }
        }
    }

    /// Where a turn is when the jump arrives.
    enum Phase: CaseIterable { case navigating, painting }

    /// Fake navigator: a page number with a first and last page.
    @MainActor private final class Book {
        var page = 5
        var calls: [Bool] = []
        let navigation = Gate()
        let paint = Gate()
        func gate(_ phase: Phase) -> Gate { phase == .navigating ? navigation : paint }
        func turn(_ forward: Bool) async -> Bool {
            calls.append(forward)
            await navigation.pass()
            await Task.yield()
            let next = page + (forward ? 1 : -1)
            guard (0...10).contains(next) else { return false }
            page = next
            return true
        }
    }

    private let host = UIView(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
    private let book = Book()

    private func makeDriver() -> PageTurnDriver {
        host.addSubview(UIView(frame: host.bounds))
        return PageTurnDriver(
            host: host,
            turnPage: { [book] in await book.turn($0) },
            isRightToLeft: { false },
            reduceMotion: { false },
            awaitPaint: { [book] in
                await book.paint.pass()
                await Task.yield()
            }
        )
    }

    @Test func rapidTurnsAllHappen() async {
        let driver = makeDriver()
        for _ in 0..<5 { driver.turn(.forward) }
        await driver.waitUntilIdle()
        #expect(book.page == 10)
        #expect(book.calls.count == 5)
    }

    @Test func mixedTurnsKeepTheirOrder() async {
        let driver = makeDriver()
        driver.turn(.forward)
        driver.turn(.backward)
        driver.turn(.backward)
        await driver.waitUntilIdle()
        #expect(book.calls == [true, false, false])
        #expect(book.page == 4)
    }

    @Test func finishingClearsTheOldPage() async {
        let driver = makeDriver()
        driver.turn(.forward)
        await driver.waitUntilIdle()
        driver.finishCurrent()
        #expect(host.subviews.count == 1)
        #expect(host.subviews[0].transform == .identity)
        #expect(host.subviews[0].alpha == 1)
    }

    @Test func committedDragStaysTurned() async {
        let driver = makeDriver()
        driver.beginDrag(.forward)
        driver.updateDrag(translationX: -120)
        await driver.waitUntilIdle()
        #expect(host.subviews.last?.transform.tx == -120)
        driver.endDrag(commit: true)
        driver.finishCurrent()
        await driver.waitUntilIdle()
        #expect(book.page == 6)
        #expect(host.subviews.count == 1)
    }

    @Test(arguments: [true, false])
    func abandonedDragTurnsBack(releasedBeforePageWasReady: Bool) async {
        let driver = makeDriver()
        driver.beginDrag(.forward)
        if !releasedBeforePageWasReady { await driver.waitUntilIdle() }
        driver.endDrag(commit: false)
        await driver.waitUntilIdle()
        driver.finishCurrent()
        await driver.waitUntilIdle()
        #expect(book.page == 5)
        #expect(host.subviews.count == 1)
    }

    @Test func tapAfterAbandonedDragTurnsBackFirst() async {
        let driver = makeDriver()
        driver.beginDrag(.forward)
        await driver.waitUntilIdle()
        driver.endDrag(commit: false)
        driver.turn(.forward)
        await driver.waitUntilIdle()
        #expect(book.calls == [true, false, true])
        #expect(book.page == 6)
    }

    @Test func dragAtTheLastPageDoesNotTurnBack() async {
        book.page = 10
        let driver = makeDriver()
        driver.beginDrag(.forward)
        await driver.waitUntilIdle()
        driver.endDrag(commit: false)
        await driver.waitUntilIdle()
        #expect(book.page == 10)
        #expect(book.calls == [true])
        #expect(host.subviews.count == 1)
    }

    // MARK: - Locator jumps

    /// Starts a jump to page 0 and returns once it has had a chance to run.
    private func startJump(_ driver: PageTurnDriver) async -> Task<Void, Never> {
        let jump = Task { await driver.jump { [book] in book.page = 0 } }
        for _ in 0..<10 { await Task.yield() }
        return jump
    }

    @Test func conditionalJumpIsDeclinedWhenTurnsWereRequestedSince() async {
        let driver = makeDriver()
        let serial = driver.requestSerial
        book.navigation.close()
        driver.turn(.forward)
        driver.turn(.forward)
        await book.navigation.waitUntilHolding()
        let result = await driver.jump(unlessTurnedSince: serial) { [book] in book.page = 0 }
        #expect(result == nil)
        book.navigation.open()
        await driver.waitUntilIdle()
        // Nothing was voided: both queued turns ran and the jump did not.
        #expect(book.calls == [true, true])
        #expect(book.page == 7)
    }

    @Test func externalNavigationDeclinesAConditionalJump() async {
        let driver = makeDriver()
        let serial = driver.requestSerial
        driver.noteExternalNavigation()
        let result = await driver.jump(unlessTurnedSince: serial) { [book] in book.page = 0 }
        #expect(result == nil)
        #expect(book.page == 5)
    }

    @Test func conditionalJumpRunsWhenNoTurnWasRequestedSince() async {
        let driver = makeDriver()
        driver.turn(.forward)
        await driver.waitUntilIdle()
        let result = await driver.jump(unlessTurnedSince: driver.requestSerial) { [book] in
            book.page = 0
            return true
        }
        #expect(result == true)
        #expect(book.page == 0)
    }

    @Test(arguments: Phase.allCases)
    func jumpDropsInFlightAndQueuedTurns(phase: Phase) async {
        let driver = makeDriver()
        book.gate(phase).close()
        for _ in 0..<3 { driver.turn(.forward) }
        await book.gate(phase).waitUntilHolding()
        let jump = await startJump(driver)
        // The old page is gone at once, but the jump waits for the navigator.
        #expect(host.subviews.count == 1)
        #expect(book.page != 0)
        book.gate(phase).open()
        await jump.value
        await driver.waitUntilIdle()
        #expect(book.calls == [true])
        #expect(book.page == 0)
        #expect(host.subviews.count == 1)
        #expect(host.subviews[0].alpha == 1)
    }

    @Test(arguments: Phase.allCases)
    func jumpDropsTheRollbackOfAnUnfinishedDrag(phase: Phase) async {
        let driver = makeDriver()
        book.gate(phase).close()
        driver.beginDrag(.forward)
        await book.gate(phase).waitUntilHolding()
        driver.endDrag(commit: false)
        let jump = await startJump(driver)
        book.gate(phase).open()
        await jump.value
        await driver.waitUntilIdle()
        #expect(book.calls == [true])
        #expect(book.page == 0)
        #expect(host.subviews.count == 1)
    }

    @Test func jumpDropsAQueuedRollback() async {
        let driver = makeDriver()
        driver.beginDrag(.forward)
        await driver.waitUntilIdle()
        driver.endDrag(commit: false)
        driver.finishCurrent()  // queues the turn back
        await driver.jump { [book] in book.page = 0 }
        await driver.waitUntilIdle()
        #expect(book.calls == [true])
        #expect(book.page == 0)
        #expect(host.subviews.count == 1)
    }

    @Test func releasingAFingerAfterAJumpDoesNothing() async {
        let driver = makeDriver()
        driver.beginDrag(.forward)
        await driver.waitUntilIdle()
        await driver.jump { [book] in book.page = 0 }
        driver.updateDrag(translationX: -50)
        driver.endDrag(commit: false)
        await driver.waitUntilIdle()
        #expect(book.calls == [true])
        #expect(book.page == 0)
        #expect(host.subviews[0].transform == .identity)
    }

    @Test func turnRequestedDuringAJumpRunsAfterIt() async {
        let driver = makeDriver()
        let arrival = Gate()
        arrival.close()
        let jump = Task {
            await driver.jump { [book] in
                await arrival.pass()
                book.page = 0
            }
        }
        await arrival.waitUntilHolding()
        driver.turn(.forward)
        for _ in 0..<10 { await Task.yield() }
        #expect(book.calls.isEmpty)
        arrival.open()
        await jump.value
        await driver.waitUntilIdle()
        #expect(book.page == 1)
    }

    // MARK: - Memory

    @Test func finishedTurnReleasesItsSnapshot() async {
        let driver = makeDriver()
        driver.turn(.forward)
        await driver.waitUntilIdle()
        weak var snapshot: UIView?
        autoreleasepool {
            snapshot = host.subviews.last
            #expect(host.subviews.count == 2)
            driver.finishCurrent()
            CATransaction.flush()
        }
        #expect(snapshot == nil)
    }

    @Test(arguments: [
        (CGFloat(-40), CGFloat(0), true),    // far enough
        (-20, -400, true),                   // short flick
        (-20, -100, false),                  // short and slow
        (-100, 500, false),                  // flicked back
        (40, 0, false),                      // dragged the other way
    ])
    func dragCommitRule(distance: CGFloat, velocity: CGFloat, expected: Bool) {
        #expect(PageTurnDriver.commitsDrag(
            distance: distance, velocity: velocity, slideSign: -1) == expected)
    }
}
