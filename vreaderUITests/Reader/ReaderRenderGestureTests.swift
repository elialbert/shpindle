// Purpose: Task 0051 — touches on decorated pages must not break the reader.
// After each gesture over a highlight, ink, a link or plain text, a tap still
// toggles the HUD and taps still turn pages. Guards task 0049, where a touch
// lifting over a highlight left the reader deaf to taps.
//
// @coordinates-with: ReaderRenderTestCase.swift, ReaderTapObserver.swift

import XCTest

@MainActor
final class ReaderRenderGestureTests: ReaderRenderTestCase {

    /// One launch, walking forward through the decorated pages: the plan has a
    /// five minute budget and every extra launch costs half a minute of it.
    func testGesturesOverDecoratedPages() throws {
        launch(position: "ink")
        openBook()

        // The seeded strokes run across the middle of the page.
        XCTAssertTrue(try currentPage().holds(0.30), "on the ink page")
        exerciseGestures(on: "ink", aim: middle)

        try turnForward(to: 0.55)
        exerciseGestures(
            on: "highlight", aim: try XCTUnwrap(touchPoints()?.highlight),
            dragFrom: try XCTUnwrap(touchPoints()?.drag)
        )

        try turnForward(to: 0.62)
        XCTAssertNil(touchPoints()?.highlight, "a page without highlights")
        XCTAssertNil(touchPoints()?.link, "a page without links")
        exerciseGestures(on: "plain text", aim: middle)

        // Last: the closing tap follows the link out of the chapter.
        try turnForward(to: 0.70)
        exerciseGestures(on: "link", aim: try XCTUnwrap(touchPoints()?.link))
    }

    // MARK: - Helpers

    private var middle: [Double] { [screen.width / 2, screen.height / 2] }

    private func turnForward(to progression: Double) throws {
        while try !currentPage().holds(progression) {
            turnForward("on the way to \(progression)")
        }
    }

    /// The drag runs straight up or down: a sideways one is taken over by the
    /// page's pan, which cancels the touch before it can lift over the target.
    private func exerciseGestures(on target: String, aim: [Double], dragFrom: [Double]? = nil) {
        let spot = point(aim[0], aim[1])
        let start = dragFrom ?? [aim[0], aim[1] + 60]

        // Drags first: they lift over the target, which a link tap would leave.
        point(start[0], start[1]).press(forDuration: 0.05, thenDragTo: spot)
        assertReaderResponds(after: "a drag that lifted over the \(target)", andTurnsBack: false)

        // The reader is now a page on; flick back onto the target.
        point(max(10, aim[0] - 150), aim[1]).press(
            forDuration: 0.01, thenDragTo: spot, withVelocity: .fast, thenHoldForDuration: 0
        )
        assertReaderResponds(after: "a flick back onto the \(target)")

        spot.press(forDuration: 1.3)
        waitForHighlightCard(target)
        assertReaderResponds(after: "a long press on the \(target)")

        spot.tap()
        waitForHighlightCard(target)
        assertReaderResponds(after: "a tap on the \(target)")
    }

    /// Gives the card time to come up, so that it is not still on its way when
    /// the next tap lands.
    private func waitForHighlightCard(_ target: String) {
        guard target == "highlight" else { return }
        _ = app.buttons["highlightPopoverClose"].waitForExistence(timeout: 5)
    }

    private func assertReaderResponds(after gesture: String, andTurnsBack: Bool = true) {
        closeHighlightCard()
        let back = app.buttons[AccessibilityID.readerBackButton]
        blankPoint().tap()
        // One tap is enough unless the gesture left a text selection to
        // dismiss first.
        // Existence, not hittability: asking the latter of a HUD still sliding in
        // can fail the test.
        if !back.waitForExistence(timeout: 3) {
            XCTAssertTrue(
                showReaderHUD(in: app, at: offset(of: blankPoint()), timeout: 20),
                "a tap should show the HUD after \(gesture)"
            )
        }
        blankPoint().tap()
        XCTAssertTrue(
            back.waitForDisappearance(timeout: 10),
            "a tap should hide the HUD after \(gesture)"
        )
        turnForward("after \(gesture)")
        if andTurnsBack { turnBack("after \(gesture)") }
    }

    /// A tap or long press on a highlight opens its card, which covers the
    /// middle of the page.
    private func closeHighlightCard() {
        let close = app.buttons["highlightPopoverClose"]
        guard close.exists else { return }
        close.tap()
        XCTAssertTrue(close.waitForDisappearance(timeout: 10), "the highlight card should close")
    }

    private func offset(of coordinate: XCUICoordinate) -> CGVector {
        let location = coordinate.screenPoint
        return CGVector(dx: location.x / screen.width, dy: location.y / screen.height)
    }
}
