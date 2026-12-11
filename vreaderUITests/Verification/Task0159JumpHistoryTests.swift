// Purpose: Task 0159 — a search result and a highlight in the Notes list both
// leave a Back pill that returns to the exact page, and the history survives
// closing and reopening the book.
//
// @coordinates-with: ReaderJumpHistory.swift, ReadiumEPUBHost+JumpHistory.swift,
//   Task0015LinkNavigationHistoryTests.swift

import XCTest

@MainActor
final class Task0159JumpHistoryTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = launchApp(
            seed: .epubFixture,
            resetPreferences: true,
            extraLaunchArguments: ["--link-history-fixture", "--jump-history-highlight"]
        )
    }

    override func tearDownWithError() throws {
        app = nil
    }

    private var web: XCUIElement { app.webViews.firstMatch }
    private var back: XCUIElement { app.buttons["readerLinkHistoryBack"] }
    private var forward: XCUIElement { app.buttons["readerLinkHistoryForward"] }

    private func assertPage(_ heading: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(web.staticTexts[heading].waitForExistence(timeout: 45), heading, file: file, line: line)
    }

    private func openBook() {
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 20))
        card.tap()
    }

    private func showHUD() {
        XCTAssertTrue(showReaderHUD(in: app))
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "task0159-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testSearchAndHighlightJumpsGoBackAndSurviveReopen() {
        openBook()
        assertPage("History Start")
        showHUD()
        XCTAssertFalse(back.exists, "no history before any jump")

        // Search → result → Back.
        app.buttons[AccessibilityID.readerSearchButton].tap()
        let field = app.textFields[AccessibilityID.searchTextField]
        XCTAssertTrue(field.waitForExistence(timeout: 45))
        field.tap()
        field.typeText("History Note 2")
        // The index matches words, so the first hit may be another note; pick note 2's.
        let result = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH 'searchResult_' AND label CONTAINS 'Note 2'")).firstMatch
        XCTAssertTrue(result.waitForHittable(timeout: 30), "search result")
        result.tap()
        assertPage("History Note 2")
        showHUD()
        XCTAssertTrue(back.waitForHittable(timeout: 10), "Back after a search jump")
        shot("after-search")
        back.tap()
        assertPage("History Start")
        XCTAssertTrue(forward.waitForHittable(timeout: 10), "Forward to the search result")

        // Highlight in the Notes list → Back.
        let notes = app.buttons[AccessibilityID.readerAnnotationsButton]
        if !notes.waitForHittable(timeout: 2) { showHUD() }
        XCTAssertTrue(notes.waitForHittable(timeout: 10))
        notes.tap()
        XCTAssertTrue(app.otherElements[AccessibilityID.highlightsSheet].waitForExistence(timeout: 10))
        let card = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'highlightCard-'")).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 10), "seeded highlight row")
        card.tap()
        assertPage("History Note 3")
        showHUD()
        XCTAssertTrue(back.waitForHittable(timeout: 10), "Back after a highlight jump")
        XCTAssertFalse(forward.exists, "a new jump clears Forward")
        shot("after-highlight")

        // Close and reopen: the book opens on note 3 and Back still goes to the start.
        app.buttons[AccessibilityID.readerBackButton].firstMatch.tap()
        openBook()
        assertPage("History Note 3")
        showHUD()
        XCTAssertTrue(back.waitForHittable(timeout: 15), "Back survives closing the book")
        shot("after-reopen")
        back.tap()
        assertPage("History Start")
        XCTAssertTrue(forward.waitForHittable(timeout: 10))
    }
}
