// Purpose: Task 0233 — swiping the note sheet down must not silently discard typed text
// (EPUB AddNoteSheet); an empty note can still be swiped away; Cancel always works.
//
// @coordinates-with: ReadiumEPUBHost+Annotations.swift, AddNoteSheet

import XCTest

@MainActor
final class Task0233NoteSwipeDownTests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = launchApp(seed: .epubFixture, resetPreferences: true)
    }

    override func tearDownWithError() throws { app = nil }

    private func openNoteSheet() -> XCUIElement {
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20))
        for _ in 0..<3 {
            if card.exists { card.tap() }
            if showReaderHUD(in: app, timeout: 15) { break }
        }
        XCTAssertTrue(app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 45))
        let back = app.buttons[AccessibilityID.readerBackButton]
        if back.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(back.waitForDisappearance(timeout: 5))
        }
        let para = app.webViews.staticTexts.element(boundBy: 1)
        XCTAssertTrue(para.waitForExistence(timeout: 10))
        let f = para.frame
        let dy = (f.minY + min(14, f.height * 0.5)) / app.frame.height
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: dy)).press(forDuration: 1.2)
        let note = app.buttons["Note"]
        XCTAssertTrue(note.waitForHittable(timeout: 5))
        note.tap()
        let editor = app.descendants(matching: .any)["addNoteTextEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        return editor
    }

    private func swipeSheetDown() {
        // Drag from the sheet's title bar (level with Cancel) to the bottom of the screen.
        let cancel = app.buttons["addNoteCancel"]
        let y = cancel.frame.midY / app.frame.height
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)).press(
            forDuration: 0.1,
            thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99)))
    }

    func test_swipeDown_withTypedText_keepsTheSheetAndTheText() {
        let editor = openNoteSheet()
        editor.typeText("keep me")
        swipeSheetDown()
        Thread.sleep(forTimeInterval: 1)
        let still = app.descendants(matching: .any)["addNoteTextEditor"]
        XCTAssertTrue(still.exists, "sheet must stay while the note has text")
        XCTAssertTrue((still.value as? String ?? "").contains("keep me"), "typed text must survive")
        app.buttons["addNoteCancel"].tap()
        XCTAssertTrue(still.waitForDisappearance(timeout: 5), "Cancel still closes the sheet")
    }

    func test_swipeDown_withEmptyText_dismisses() {
        let editor = openNoteSheet()
        swipeSheetDown()
        XCTAssertTrue(editor.waitForDisappearance(timeout: 5), "an empty note can be swiped away")
    }
}
