// Task 0134: hold then slide on the right edge changes brightness (and only
// brightness); a quick swipe there still turns the page. Uses the render
// harness's page log to prove the position.

import XCTest

@MainActor
final class EdgeBrightnessGestureUITests: ReaderRenderTestCase {
    override func setUp() async throws {
        try await super.setUp()
        // Keep the bar up long enough for the snapshot; the app reads this in DEBUG only.
        launchEnvironment["EDGE_BRIGHTNESS_FADE_SECONDS"] = "30"
        launchEnvironment["EDGE_BRIGHTNESS_FAKE"] = "0.5" // the simulator ignores real writes
        launch(position: "plain")
        openBook()
    }

    private var bar: XCUIElement { app.descendants(matching: .any)["edgeBrightnessBar"] }

    private func percent(_ element: XCUIElement) -> Int? {
        (element.value as? String).flatMap { Int($0.split(separator: " ").first ?? "") }
    }

    private func edge(_ dy: Double) -> XCUICoordinate { point(screen.width * 0.97, screen.height * dy) }

    func testHoldThenDragChangesBrightnessWithoutMovingThePage() throws {
        let before = try currentPage()
        // Down first, then up: whichever way the starting level sits, one direction moves it.
        edge(0.3).press(forDuration: 1.0, thenDragTo: edge(0.7))
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "hold + drag shows the bar")
        let low = percent(bar)
        edge(0.7).press(forDuration: 1.0, thenDragTo: edge(0.3))
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        let high = percent(bar)
        XCTAssertNotNil(low); XCTAssertNotNil(high)
        XCTAssertGreaterThan(high ?? 0, low ?? 100, "dragging up is brighter than dragging down")
        XCTAssertEqual(try currentPage(), before, "an activated drag never moves the page")
    }

    func testQuickSwipeOnEdgeDoesNotShowBar() {
        edge(0.6).press(forDuration: 0.05, thenDragTo: edge(0.4))
        XCTAssertFalse(bar.waitForExistence(timeout: 1.5), "a quick brush must not activate")
    }

    func testHorizontalSwipeStillTurnsPageWithHUDHidden() throws {
        let from = try currentPage()
        let mark = events().count
        // Starts in the zone, moves sideways at once: a page-turn swipe.
        point(screen.width * 0.96, screen.height / 2).press(
            forDuration: 0.01, thenDragTo: point(screen.width * 0.3, screen.height / 2),
            withVelocity: .fast, thenHoldForDuration: 0)
        waitForEvents(after: mark, "a swipe to turn the page") {
            $0.compactMap(\.shownPage).last.map { $0.page == from.page + 1 } == true
        }
        XCTAssertFalse(bar.exists)
    }

    /// Task 0151: the level the gesture set stays in force after leaving the
    /// reader and on reopening a book (nothing restores or re-applies it).
    func testBrightnessSetByGestureSurvivesLeavingAndReopening() throws {
        edge(0.7).press(forDuration: 1.0, thenDragTo: edge(0.3))
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        let set = try XCTUnwrap(percent(bar))
        XCTAssertNotEqual(set, 50, "the drag changed the level from the fake's 50%")
        closeBook()
        openBook()
        // A hold with no movement shows the level now in force.
        edge(0.5).press(forDuration: 1.0)
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        XCTAssertEqual(percent(bar), set, "no restore: the level is still the one the gesture set")
    }
}
