// Task 0078: "Go to page…" from the Contents sheet jumps the EPUB and the
// resting chrome label reports that page ("Page X of N").

import XCTest

@MainActor
final class ReaderGoToPageTests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = launchApp(seed: .epubFixture)
    }

    override func tearDownWithError() throws { app = nil }

    private func openSeededBook() -> Bool {
        let card = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")
        ).firstMatch
        let row = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'bookRow_'")
        ).firstMatch
        for _ in 0..<3 {
            if card.waitForExistence(timeout: 15) {
                if card.waitForHittable(timeout: 8) || card.exists { card.tap() }
            } else if row.waitForExistence(timeout: 3) {
                if row.waitForHittable(timeout: 8) || row.exists { row.tap() }
            }
            if showReaderHUD(in: app, timeout: 20) { return true }
        }
        return false
    }

    private func openTOC() {
        let button = app.buttons[AccessibilityID.readerContentsButton]
        if !button.waitForExistence(timeout: 3) { app.tap() }
        XCTAssertTrue(button.waitForHittable(timeout: 10))
        button.tap()
        XCTAssertTrue(app.otherElements[AccessibilityID.tocSheet].waitForExistence(timeout: 5))
    }

    func testGoToPageFromContentsSheetUpdatesScrubberLabel() {
        XCTAssertTrue(openSeededBook(), "Seeded EPUB should open")
        openTOC()

        // The page map loads off the main thread after open; the row appears when ready.
        let goTo = app.buttons["tocGoToPageButton"]
        XCTAssertTrue(goTo.waitForExistence(timeout: 20), "Go to page row should appear")
        goTo.tap()

        // Invalid entry: inline error, sheet stays.
        let field = app.textFields["goToPageField"]
        if !field.waitForExistence(timeout: 5) { print("HIERARCHY:\n\(app.debugDescription)") }
        XCTAssertTrue(field.exists, "Go to page field should appear")
        field.tap()
        field.typeText("0")
        app.buttons["goToPageGo"].tap()
        XCTAssertTrue(app.staticTexts["goToPageError"].waitForExistence(timeout: 3))
        XCTAssertTrue(field.exists, "Sheet stays open on invalid input")

        // Valid entry: jumps and closes.
        field.clearAndType("2")
        app.buttons["goToPageGo"].tap()
        XCTAssertTrue(app.otherElements["goToPageSheet"].waitForNonExistence(timeout: 5))

        let label = app.descendants(matching: .any)["readerProgressLabel"]
        if !label.waitForExistence(timeout: 3) { app.tap() }
        XCTAssertTrue(label.waitForExistence(timeout: 10))
        XCTAssertTrue(
            label.label.contains("Page 2 of"),
            "Progress label should show the jumped page, got: \(label.label)"
        )
    }
}

private extension XCUIElement {
    func clearAndType(_ text: String) {
        guard let current = value as? String, !current.isEmpty else { typeText(text); return }
        tap()
        typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count) + text)
    }
}
