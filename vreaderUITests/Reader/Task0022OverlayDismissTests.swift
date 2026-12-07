import XCTest

@MainActor
final class Task0022OverlayDismissTests: XCTestCase {
    func testChromeReservesMarginsWithoutMovingEPUBText() {
        continueAfterFailure = false
        let app = launchApp(seed: .multiChapterEPUB, resetPreferences: true)
        let card = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")
        ).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 20))
        card.tap()

        let back = app.buttons[AccessibilityID.readerBackButton]
        let display = app.buttons[AccessibilityID.readerSettingsButton]
        let webView = app.webViews.firstMatch
        XCTAssertTrue(webView.waitForExistence(timeout: 45))
        XCTAssertTrue(display.waitForHittable(timeout: 10))
        let statusBar = app.statusBars.firstMatch
        let statusBarMaxY = statusBar.exists ? statusBar.frame.maxY : 0
        XCTAssertGreaterThanOrEqual(back.frame.minY, statusBarMaxY)
        // XCUI does not expose the status-bar element on current simulator OSes;
        // retain a Dynamic Island safe-area floor so this assertion still guards
        // against placing Back underneath the island.
        XCTAssertGreaterThanOrEqual(back.frame.minY, 59)
        XCTAssertGreaterThan(webView.frame.minY, back.frame.maxY)
        let scrubber = app.descendants(matching: .any)["readingProgressScrubber"]
        XCTAssertTrue(scrubber.waitForExistence(timeout: 10))
        XCTAssertLessThan(webView.frame.maxY, scrubber.frame.minY)

        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        for (theme, screenshot) in [("Paper", "paper-shown"), ("Sepia", "light-sepia-shown"), ("Dark", "dark-shown")] {
            display.tap()
            let swatch = app.buttons["\(theme) theme"]
            XCTAssertTrue(swatch.waitForHittable(timeout: 5))
            swatch.tap()
            app.buttons["sheetCloseButton"].tap()
            XCTAssertTrue(swatch.waitForDisappearance(timeout: 10))
            if !back.exists { center.tap() }
            XCTAssertTrue(display.waitForHittable(timeout: 10))
            attachScreenshot(named: screenshot)
        }

        let shownViewport = webView.frame
        let firstText = webView.staticTexts.firstMatch
        XCTAssertTrue(firstText.waitForExistence(timeout: 10))
        let shownTextFrame = firstText.frame
        let shownText = firstText.label
        center.tap()
        XCTAssertTrue(back.waitForDisappearance(timeout: 5))
        XCTAssertTrue(display.waitForDisappearance(timeout: 5))
        XCTAssertEqual(webView.frame, shownViewport)
        XCTAssertEqual(firstText.frame, shownTextFrame)
        XCTAssertEqual(firstText.label, shownText)
        attachScreenshot(named: "dark-hidden")

        center.tap()
        XCTAssertTrue(display.waitForHittable(timeout: 5))
        XCTAssertEqual(webView.frame, shownViewport)
        XCTAssertEqual(firstText.frame, shownTextFrame)
    }

    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testPageGesturesWhileChromeIsVisible() {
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
