// Purpose: Task 0176 — the note editor takes keyboard focus as soon as it appears, on
// the Readium EPUB paths: (1) selection card → Note → AddNoteSheet; (2) tap an existing
// highlight → "Add a note" → inline card editor; (3) Edit note on a highlight that has one.
//
// @coordinates-with: NoteFieldAutoFocus.swift, AddNoteSheet.swift, HighlightActionCardView.swift

import XCTest

@MainActor
final class Task0176NoteKeyboardTests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = launchApp(seed: .epubFixture, resetPreferences: true)
    }

    override func tearDownWithError() throws { app = nil }

    private func openEPUB() {
        let card = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")
        ).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20))
        for _ in 0..<3 {
            if card.exists { card.tap() }
            if showReaderHUD(in: app, timeout: 15) { break }
        }
        XCTAssertTrue(app.buttons[AccessibilityID.readerSettingsButton].waitForExistence(timeout: 20))
        XCTAssertTrue(app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 45))
    }

    private func wordCoord() -> XCUICoordinate {
        let back = app.buttons[AccessibilityID.readerBackButton]
        if back.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(back.waitForDisappearance(timeout: 5))
        }
        let para = app.webViews.staticTexts.element(boundBy: 1)
        XCTAssertTrue(para.waitForExistence(timeout: 10))
        let f = para.frame
        let dy = (f.minY + min(14, f.height * 0.5)) / app.frame.height
        return app.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: dy))
    }

    private func hasFocus(_ element: XCUIElement) -> Bool {
        (element.value(forKey: "hasKeyboardFocus") as? Bool) ?? false
    }

    private func assertFocusedWithKeyboard(_ editor: XCUIElement, _ what: String) {
        XCTAssertTrue(editor.waitForExistence(timeout: 5), "\(what): editor should exist")
        let focused = NSPredicate { _, _ in self.hasFocus(editor) }
        let exp = XCTNSPredicateExpectation(predicate: focused, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [exp], timeout: 5), .completed,
                       "\(what): note field should have keyboard focus without a tap")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5),
                      "\(what): keyboard should be showing")
    }

    /// Fresh selection → Note → sheet focused; Cancel hides the keyboard.
    func test_newSelection_noteSheet_focusedOnAppear() {
        openEPUB()
        wordCoord().press(forDuration: 1.2)
        let note = app.buttons["Note"]
        XCTAssertTrue(note.waitForHittable(timeout: 5))
        note.tap()
        let editor = app.descendants(matching: .any)["addNoteTextEditor"]
        assertFocusedWithKeyboard(editor, "selection → Note")
        app.buttons["addNoteCancel"].tap()
        XCTAssertTrue(editor.waitForDisappearance(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForDisappearance(timeout: 5),
                      "keyboard should hide after Cancel")
    }

    /// Highlight, tap it, Add a note → editor focused; then Save and Edit note → focused again.
    func test_tapExistingHighlight_addAndEditNote_focusedOnAppear() {
        openEPUB()
        let coord = wordCoord()
        coord.press(forDuration: 1.2)
        let swatch = app.buttons["Yellow highlight"]
        XCTAssertTrue(swatch.waitForHittable(timeout: 5))
        swatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["selectionPopover"].waitForDisappearance(timeout: 5))
        Thread.sleep(forTimeInterval: 1)

        coord.tap()
        XCTAssertTrue(app.descendants(matching: .any)["highlightPopoverCard"].waitForExistence(timeout: 5))
        let add = app.buttons["highlightPopoverAddNote"]
        XCTAssertTrue(add.waitForHittable(timeout: 5))
        add.tap()
        let editor = app.descendants(matching: .any)["highlightPopoverNoteEditor"]
        assertFocusedWithKeyboard(editor, "tap highlight → Add note")
        editor.typeText("focus note")
        app.buttons["highlightPopoverEditSave"].tap()

        let edit = app.buttons["highlightPopoverEditNote"]
        XCTAssertTrue(edit.waitForHittable(timeout: 5))
        edit.tap()
        assertFocusedWithKeyboard(
            app.descendants(matching: .any)["highlightPopoverNoteEditor"], "Edit note")
    }
}
