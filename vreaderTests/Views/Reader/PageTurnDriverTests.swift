// Purpose: Tests for PageTurnDriver — every requested turn happens, in order,
// without waiting for the previous animation; abandoned drags turn back.
//
// @coordinates-with PageTurnDriver.swift

import Testing
import UIKit
@testable import vreader

@Suite("PageTurnDriver")
@MainActor
struct PageTurnDriverTests {

    /// Fake navigator: a page number with a first and last page.
    @MainActor private final class Book {
        var page = 5
        var calls: [Bool] = []
        func turn(_ forward: Bool) async -> Bool {
            calls.append(forward)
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
            awaitPaint: { await Task.yield() }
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
