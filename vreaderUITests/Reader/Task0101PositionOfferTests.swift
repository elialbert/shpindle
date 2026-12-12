// Purpose: The position-offer prompt in the reader (task 0101, booksync §16.6).
// A seeded offer from "iPad" at chapter 3 shows on open; Go moves the reader
// there and the prompt is gone on the next open; closing keeps it for next open.

import XCTest

@MainActor
final class Task0101PositionOfferTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Screenshot attachment; also written to $TEAM_SHOTS_DIR (outside the repo) when set.
    /// Reader theme for screenshot runs: $READER_THEME (paper, sepia, dark, photo) when set.
    private var themeArguments: [String] {
        ProcessInfo.processInfo.environment["READER_THEME"].map { ["-readerTheme", $0] } ?? []
    }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["TEAM_SHOTS_DIR"] {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    private func openSeededBook(_ app: XCUIApplication) -> XCUIElement {
        tapBook(titled: "Multi-Chapter EPUB Fixture", in: app)
        return app.descendants(matching: .any)["positionOffer.banner"]
    }

    func testGoMovesToOfferedChapterAndIsNotAskedAgain() throws {
        let app = launchApp(seed: .multiChapterEPUB, extraLaunchArguments: ["--seed-position-offer"] + themeArguments)
        let banner = openSeededBook(app)
        XCTAssertTrue(banner.waitForExistence(timeout: 15), "offer prompt did not appear on open")
        let message = app.staticTexts["positionOffer.message"]
        XCTAssertTrue(message.label.contains("Your iPad is at Chapter Three (62%)"), message.label)
        shot("offer-banner")

        app.buttons["positionOffer.go"].tap()
        XCTAssertTrue(banner.waitForNonExistence(timeout: 5))
        let charlie = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS 'CHARLIE'")).firstMatch
        XCTAssertTrue(charlie.waitForExistence(timeout: 10), "reader did not move to chapter 3")

        XCTAssertTrue(showReaderHUD(in: app))
        // Task 0159: the other device's move is one Back away from undo.
        let historyBack = app.buttons["readerLinkHistoryBack"]
        XCTAssertTrue(historyBack.waitForHittable(timeout: 10), "Go left no Back")
        app.buttons[AccessibilityID.readerBackButton].firstMatch.tap()
        let reopened = openSeededBook(app)
        XCTAssertTrue(charlie.waitForExistence(timeout: 10), "chapter 3 not kept as the local position")
        XCTAssertFalse(reopened.waitForExistence(timeout: 3), "answered offer was asked again")
        XCTAssertTrue(showReaderHUD(in: app))
        XCTAssertTrue(historyBack.waitForHittable(timeout: 10), "Back did not survive reopening")
    }

    /// Task 0159 review: Go right after opening records the place the book
    /// opened at (chapter 2, this device's saved position), not the book's start.
    func testBackAfterGoReturnsToTheOpeningPlace() throws {
        let app = launchApp(
            seed: .multiChapterEPUB, extraLaunchArguments: ["--seed-position-offer", "--seed-local-position-bravo"])
        let banner = openSeededBook(app)
        XCTAssertTrue(banner.waitForExistence(timeout: 15), "offer prompt did not appear on open")
        app.buttons["positionOffer.go"].tap()
        let charlie = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS 'CHARLIE'")).firstMatch
        XCTAssertTrue(charlie.waitForExistence(timeout: 10), "reader did not move to chapter 3")
        XCTAssertTrue(showReaderHUD(in: app))
        let historyBack = app.buttons["readerLinkHistoryBack"]
        XCTAssertTrue(historyBack.waitForHittable(timeout: 10), "Go left no Back")
        historyBack.tap()
        let bravo = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS 'BRAVO'")).firstMatch
        XCTAssertTrue(bravo.waitForExistence(timeout: 10), "Back did not return to chapter 2")
    }

    func testCloseKeepsOfferForNextOpen() throws {
        let app = launchApp(seed: .multiChapterEPUB, extraLaunchArguments: ["--seed-position-offer"])
        let banner = openSeededBook(app)
        XCTAssertTrue(banner.waitForExistence(timeout: 15))
        app.buttons["positionOffer.close"].tap()
        XCTAssertTrue(banner.waitForNonExistence(timeout: 5))

        XCTAssertTrue(showReaderHUD(in: app))
        app.buttons[AccessibilityID.readerBackButton].firstMatch.tap()
        XCTAssertTrue(openSeededBook(app).waitForExistence(timeout: 15), "closed offer was not kept")
    }
}
