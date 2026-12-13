// Purpose: Task 0183 — a swipe that starts on the page turns it while the HUD is
// showing, and the HUD stays up. A drag on the HUD's scrubber is the scrubber's
// own and never turns the page.
//
// @coordinates-with: ReaderRenderTestCase.swift, ReadiumEPUBHost+Navigation.swift

import XCTest

@MainActor
final class ReaderRenderHUDSwipeTests: ReaderRenderTestCase {

    func testSwipesTurnThePageWithTheHUDUp() throws {
        launch(position: "plain")
        openBook()
        assertNoVerticalScroll()
        let back = app.buttons[AccessibilityID.readerBackButton]
        XCTAssertTrue(showReaderHUD(in: app, at: blankOffset()), "the HUD")

        let start = try currentPage()
        var mark = events().count
        swipe(from: 0.8, to: 0.2)
        waitForEvents(after: mark, "a swipe forward with the HUD up", timeout: 30) {
            $0.compactMap(\.shownPage).last.map { $0.page == start.page + 1 } == true
        }
        XCTAssertTrue(back.isHittable, "the HUD stays up after a swipe forward")

        mark = events().count
        swipe(from: 0.2, to: 0.8)
        waitForEvents(after: mark, "a swipe back with the HUD up", timeout: 30) {
            $0.compactMap(\.shownPage).last.map { $0.page == start.page } == true
        }
        XCTAssertTrue(back.isHittable, "the HUD stays up after a swipe back")

        // A tap still toggles the HUD.
        blankPoint().tap()
        XCTAssertTrue(back.waitForDisappearance(timeout: 10), "a tap hides the HUD")
    }

    func testDraggingTheScrubberDoesNotTurnThePage() throws {
        // Mid-book (about 55%), so that a drag to the left has far to go back.
        launch(position: "highlight")
        openBook()
        XCTAssertTrue(showReaderHUD(in: app, at: blankOffset()), "the HUD")
        let scrubber = app.descendants(matching: .any)["readingProgressScrubber"].firstMatch
        XCTAssertTrue(scrubber.waitForExistence(timeout: 10), "the scrubber")

        let start = try currentPage()
        let mark = events().count
        // Leftwards: a page turn by swipe would go forward; scrubbing goes back.
        let from = scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.5))
        let to = scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        from.press(forDuration: 0.1, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0.2)
        waitForSettled(after: mark)
        let end = try currentPage()
        // A page-turn swipe leftwards would land one page forward; the scrubber seeks back.
        XCTAssertLessThan(end.page, start.page - 1, "the scrubber drag seeks, it does not turn the page")
    }

    private func swipe(from: Double, to: Double) {
        let y = screen.height * 0.4
        point(screen.width * from, y).press(
            forDuration: 0.01, thenDragTo: point(screen.width * to, y),
            withVelocity: .fast, thenHoldForDuration: 0
        )
    }
}
