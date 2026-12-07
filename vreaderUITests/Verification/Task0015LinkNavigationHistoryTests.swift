import XCTest

@MainActor
final class Task0015LinkNavigationHistoryTests: XCTestCase {
    func testThreeFootnotesBackAndForward() {
        continueAfterFailure = false
        let app = launchApp(
            seed: .epubFixture,
            resetPreferences: true,
            extraLaunchArguments: ["--link-history-fixture"]
        )
        let card = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")
        ).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 20))
        card.tap()

        let back = app.buttons["readerLinkHistoryBack"]
        let forward = app.buttons["readerLinkHistoryForward"]
        let chrome = app.buttons[AccessibilityID.readerBackButton]
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let web = app.webViews.firstMatch
        func assertPage(_ index: Int) {
            let heading = index == 0 ? "History Start" : "History Note \(index)"
            XCTAssertTrue(web.staticTexts[heading].waitForExistence(timeout: 45), heading)
        }

        assertPage(0)
        XCTAssertTrue(chrome.waitForHittable(timeout: 5))
        let viewportWithoutHistory = web.frame
        XCTAssertFalse(back.exists)
        XCTAssertFalse(forward.exists)
        center.tap()
        XCTAssertTrue(chrome.waitForDisappearance(timeout: 5))
        for index in 1...3 {
            let link = web.links["Read Footnote \(index)"]
            XCTAssertTrue(link.waitForHittable(timeout: 15), "Footnote \(index)")
            link.tap()
            assertPage(index)
        }

        center.tap()
        XCTAssertTrue(chrome.waitForHittable(timeout: 5))
        XCTAssertTrue(back.waitForHittable(timeout: 10))
        XCTAssertGreaterThanOrEqual(back.frame.minY, web.frame.maxY)
        for index in (0...2).reversed() {
            XCTAssertTrue(back.waitForHittable(timeout: 10))
            back.tap()
            assertPage(index)
            if index == 2 {
                XCTAssertTrue(forward.waitForHittable(timeout: 10))
                let screenshot = XCTAttachment(screenshot: app.screenshot())
                screenshot.name = "task0015-back-and-forward"
                screenshot.lifetime = .keepAlways
                add(screenshot)
            }
        }
        XCTAssertTrue(back.waitForDisappearance(timeout: 5))
        XCTAssertTrue(forward.waitForHittable(timeout: 10))
        XCTAssertEqual(web.frame, viewportWithoutHistory)
        XCTAssertGreaterThanOrEqual(forward.frame.minY, web.frame.maxY)

        for index in 1...3 {
            XCTAssertTrue(forward.waitForHittable(timeout: 10))
            forward.tap()
            assertPage(index)
        }
        XCTAssertTrue(forward.waitForDisappearance(timeout: 5))
    }
}
