import XCTest

@MainActor
final class Task0022OverlayDismissTests: XCTestCase {
    func testPageGesturesWhileChromeIsVisible() {
        continueAfterFailure = false
        let app = launchApp(
            seed: .epubFixture,
            resetPreferences: true,
            extraLaunchArguments: ["-com.vreader.featureFlags.readiumEPUBEngine", "YES", "--link-history-fixture"]
        )
        let card = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")
        ).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 20))
        card.tap()

        let chrome = app.buttons[AccessibilityID.readerBackButton]
        let start = app.webViews.staticTexts["History Start"]
        let next = app.webViews.staticTexts["History Note 1"]
        let leftEdge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5))
        let rightEdge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5))
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        XCTAssertTrue(start.waitForExistence(timeout: 45))
        XCTAssertTrue(chrome.waitForHittable(timeout: 5))

        rightEdge.tap()
        XCTAssertTrue(chrome.waitForDisappearance(timeout: 5))
        XCTAssertTrue(start.isHittable)
        XCTAssertFalse(next.isHittable)

        center.tap()
        XCTAssertTrue(chrome.waitForHittable(timeout: 5))
        rightEdge.press(forDuration: 0.05, thenDragTo: leftEdge, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(chrome.isHittable)
        XCTAssertTrue(start.exists)

        let link = app.webViews.links["Read Footnote 1"]
        XCTAssertTrue(link.exists)
        link.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(chrome.waitForDisappearance(timeout: 5))
        XCTAssertTrue(start.isHittable)
        XCTAssertFalse(next.isHittable)

        rightEdge.tap()
        XCTAssertTrue(next.waitForHittable(timeout: 10))
        XCTAssertFalse(chrome.exists)

        center.tap()
        XCTAssertTrue(chrome.waitForHittable(timeout: 5))
        leftEdge.tap()
        XCTAssertTrue(chrome.waitForDisappearance(timeout: 5))
        XCTAssertTrue(next.isHittable)
        XCTAssertFalse(start.isHittable)

        leftEdge.tap()
        XCTAssertTrue(start.waitForHittable(timeout: 10))
        XCTAssertFalse(chrome.exists)
    }
}
