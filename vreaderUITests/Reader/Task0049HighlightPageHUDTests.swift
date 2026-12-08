// Purpose: Task 0049 — a touch that starts off a highlight and lifts over one
// must not leave the reader deaf to taps. Readium drops the lift in that case,
// which used to wedge tap recognition until the app was killed.
//
// @coordinates-with: ReaderTapObserver.swift, ReadiumReaderCoordinator+ImageViewer.swift

import XCTest

@MainActor
final class Task0049HighlightPageHUDTests: XCTestCase {
    private var app: XCUIApplication!
    /// Screen point of the highlighted word on the book's first page.
    private var word = CGPoint.zero

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = launchApp(
            seed: .multiChapterEPUB, resetPreferences: true,
            extraLaunchArguments: [readerHUDAsShippedArgument]
        )
    }

    func testHUDOpensAfterFlickingOntoHighlightedPage() {
        openBookAndHighlightWord()
        // Several lift-offs: whether the new page is already under the finger
        // when it lifts depends on timing.
        for startX in [60.0, 90.0, 60.0] {
            turnForward()
            point(startX, word.y).press(
                forDuration: 0.01, thenDragTo: point(word.x, word.y),
                withVelocity: .fast, thenHoldForDuration: 0
            )
            pause()
            assertCentreTapTogglesHUD("after flicking back onto the highlighted page")
        }
        turnForward()
        assertCentreTapTogglesHUD("one page after the highlighted page")
    }

    func testHUDOpensAfterDragLiftsOverHighlight() {
        openBookAndHighlightWord()
        turnForward()
        point(app.frame.width * 0.1, app.frame.midY).tap()
        pause()
        assertCentreTapTogglesHUD("on the highlighted page")

        // Not a page turn: down below the highlight, up on it.
        point(word.x, word.y + 60).press(forDuration: 0.05, thenDragTo: point(word.x, word.y))
        pause()
        assertCentreTapTogglesHUD("after a drag that lifted over the highlight")

        turnForward()
        assertCentreTapTogglesHUD("one page after the highlighted page")
    }

    // MARK: - Helpers

    private func openBookAndHighlightWord() {
        let card = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")
        ).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 20))
        card.tap()

        let webView = app.webViews.firstMatch
        XCTAssertTrue(webView.waitForExistence(timeout: 45))
        XCTAssertTrue(webView.waitForSettledReaderFrame())
        let paragraph = webView.staticTexts.element(boundBy: 1)
        XCTAssertTrue(paragraph.waitForHittable(timeout: 45))
        pause(2)

        let yellow = app.buttons["Yellow highlight"]
        for dx in [0.3, 0.5, 0.2] {
            let target = paragraph.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: 0.4))
            word = target.screenPoint
            target.press(forDuration: 1.3)
            if yellow.waitForExistence(timeout: 6) { break }
        }
        XCTAssertTrue(yellow.waitForHittable(timeout: 10), "selection card should offer a highlight")
        yellow.tap()
        XCTAssertTrue(yellow.waitForDisappearance(timeout: 5))
        pause(2)
    }

    private func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
    }

    private func pause(_ seconds: TimeInterval = 1) {
        Thread.sleep(forTimeInterval: seconds)
    }

    private func turnForward() {
        point(app.frame.width * 0.9, app.frame.midY).tap()
        pause()
    }

    private func assertCentreTapTogglesHUD(_ context: String) {
        let back = app.buttons[AccessibilityID.readerBackButton]
        XCTAssertFalse(back.exists, "HUD should start hidden \(context)")
        point(app.frame.midX, app.frame.midY).tap()
        XCTAssertTrue(back.waitForExistence(timeout: 5), "centre tap should show the HUD \(context)")
        point(app.frame.midX, app.frame.midY).tap()
        XCTAssertTrue(back.waitForDisappearance(timeout: 5), "centre tap should hide the HUD \(context)")
        pause()
    }
}
