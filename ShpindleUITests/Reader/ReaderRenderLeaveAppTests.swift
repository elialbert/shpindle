// Purpose: Task 0249 — leaving the app must not turn the page. A swipe up the page (a missed
// home swipe, a thumb on its way to the lock button) drifts sideways; it was declined by the
// reader's page-turn pan and turned the page through the web view's own paging instead.
//
// Key decisions:
// - The book opens at a saved place inside the chapter, so a turn has pages to go to both ways
//   and a relaunch says which page was saved.
// - The swipes are played as touch paths: an arc starts straight up and then leans over, which a
//   straight XCUICoordinate drag cannot do.
//
// @coordinates-with: ReaderRenderTestCase.swift, TouchPath.swift, ReadiumEPUBHost+Navigation.swift

import XCTest

@MainActor
final class ReaderRenderLeaveAppTests: ReaderRenderTestCase {

    func testArcSwipeThenLockKeepsThePageAndTheSavedPlace() throws {
        launch(position: "highlight")
        openBook()
        let start = try currentPage()
        let mark = events().count
        XCTAssertTrue(arcUp(leaning: -0.42), "touch synthesis")
        try lock()
        try returnToReader(after: mark)
        XCTAssertEqual(try currentPage(), start, "the page after an arc swipe and a lock")

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 30))
        relaunch()
        openBook()
        XCTAssertEqual(try currentPage(), start, "the saved page")
    }

    func testArcSwipesUpThePageNeverTurnIt() throws {
        launch(position: "highlight")
        openBook()
        let start = try currentPage()
        let mark = events().count
        for lean in [-0.42, 0.42] {
            XCTAssertTrue(arcUp(leaning: lean), "touch synthesis")
            // Leaving and coming back ends in a "settled" line, turn or no turn.
            let back = events().count
            XCUIDevice.shared.press(.home)
            XCTAssertTrue(app.wait(for: .runningBackground, timeout: 30))
            try returnToReader(after: back)
            XCTAssertEqual(try currentPage(), start, "the page after an arc leaning \(lean)")
        }
        let shown = Set(events().dropFirst(mark).compactMap(\.shownPage))
        XCTAssertEqual(shown.subtracting([start]), [], "no other page was on screen")
    }

    /// A sideways swipe that climbs a little is still a page turn.
    func testSlantedSidewaysSwipeStillTurnsThePage() throws {
        launch(position: "highlight")
        openBook()
        let start = try currentPage()
        let mark = events().count
        let from = CGPoint(x: screen.width * 0.8, y: screen.height * 0.55)
        XCTAssertTrue(
            TouchPath(at: from)
                .move(to: CGPoint(x: screen.width * 0.2, y: screen.height * 0.45), over: 0.2).perform(),
            "touch synthesis")
        waitForEvents(after: mark, "a slanted swipe to turn the page", timeout: 30) {
            $0.compactMap(\.shownPage).last.map { $0.page == start.page + 1 } == true
        }
    }

    /// A sideways swipe whose first points go up the page is one too, whole path considered.
    func testSidewaysSwipeThatSetsOffUpwardsStillTurnsThePage() throws {
        launch(position: "highlight")
        openBook()
        let start = try currentPage()
        let mark = events().count
        let w = screen.width, h = screen.height
        XCTAssertTrue(
            TouchPath(at: CGPoint(x: w * 0.85, y: h * 0.6))
                .move(to: CGPoint(x: w * 0.83, y: h * 0.56), over: 0.05)
                .move(to: CGPoint(x: w * 0.2, y: h * 0.52), over: 0.2).perform(),
            "touch synthesis")
        waitForEvents(after: mark, "a swipe that set off upwards to turn the page", timeout: 30) {
            $0.compactMap(\.shownPage).last.map { $0.page == start.page + 1 } == true
        }
    }

    // MARK: - Helpers

    /// Up the page from its lower right (or left), straight at first, then leaning over by
    /// `lean` of the screen's width.
    private func arcUp(leaning lean: Double) -> Bool {
        let w = screen.width, h = screen.height
        let x = w * (lean < 0 ? 0.8 : 0.2)
        return TouchPath(at: CGPoint(x: x, y: h * 0.75))
            .move(to: CGPoint(x: x + w * lean * 0.07, y: h * 0.67), over: 0.05)
            .move(to: CGPoint(x: x + w * lean, y: h * 0.4), over: 0.15)
            .perform()
    }

    /// The side button. Not public in XCTest, so its absence skips the test.
    private func lock() throws {
        let press = NSSelectorFromString("pressLockButton")
        try XCTSkipUnless(XCUIDevice.shared.responds(to: press), "no lock button in this XCTest")
        XCUIDevice.shared.perform(press)
        lockedForTest = true
    }

    private var lockedForTest = false

    private func returnToReader(after mark: Int) throws {
        if lockedForTest {
            // Wake, then past the lock screen (no passcode on the simulator).
            XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
            XCUIDevice.shared.press(.home)
            lockedForTest = false
        }
        app.activate()
        waitForEvents(after: mark, "the reader to settle after returning") {
            $0.contains { $0.event == "active" } && $0.last?.event == "settled"
        }
    }
}
