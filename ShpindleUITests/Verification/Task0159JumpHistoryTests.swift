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

/// Task 0159 review round 2: PDFKit follows an internal link by itself; the
/// reader still records Back to the link's page.
@MainActor
final class Task0159PDFLinkHistoryTests: XCTestCase {
    func testNativePDFLinkRecordsBack() throws {
        continueAfterFailure = false
        let app = launchApp(seed: .empty, resetPreferences: true)
        app.open(try XCTUnwrap(URL(string: "shpindle-debug://seed?fixture=pdf-links")))
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 20))
        card.tap()
        let content = app.descendants(matching: .any)["pdfReaderContainer"].firstMatch
        XCTAssertTrue(content.waitForExistence(timeout: 30))
        let label = app.buttons["readerProgressLabel"]
        let back = app.buttons["readerLinkHistoryBack"]
        let readerBack = app.buttons[AccessibilityID.readerBackButton]
        func showHUD() {
            if !readerBack.waitForHittable(timeout: 1) {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22)).tap()
            }
            XCTAssertTrue(readerBack.waitForHittable(timeout: 5), "HUD")
        }
        showHUD()
        XCTAssertTrue(label.label.hasPrefix("Page 1"), label.label)
        XCTAssertFalse(back.exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22)).tap()  // hide the HUD
        XCTAssertTrue(readerBack.waitForDisappearance(timeout: 5))

        // The link box sits in the middle of page 1.
        content.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        showHUD()
        let onPage4 = NSPredicate(format: "label BEGINSWITH 'Page 4'")
        expectation(for: onPage4, evaluatedWith: label)
        waitForExpectations(timeout: 10)
        XCTAssertTrue(back.waitForHittable(timeout: 10), "native link left no Back")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "task0159-pdf-link"
        shot.lifetime = .keepAlways
        add(shot)
        back.tap()
        expectation(for: NSPredicate(format: "label BEGINSWITH 'Page 1'"), evaluatedWith: label)
        waitForExpectations(timeout: 10)
    }
}
