// Purpose: Task 0241 — a new note's text box ends just above the keyboard, not under it, and
// Save stays tappable. Covers the highlight card (passage high, middle, low), the EPUB selection
// menu's Note sheet, the PDF highlight sheet and the PDF selection menu's note sheet.
//
// @coordinates-with: HighlightActionCardView.swift, AddNoteSheet.swift,
//   PDFReaderContainerView+Highlights.swift, Task0240NoteKeyboardLoopTests.swift

import XCTest

@MainActor
final class Task0241NoteBoxAboveKeyboardTests: XCTestCase {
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
        XCTAssertTrue(app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 45))
        let back = app.buttons[AccessibilityID.readerBackButton]
        if back.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(back.waitForDisappearance(timeout: 5))
        }
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// The box ends above the keyboard, no more than `maxGap` over it, and Save is tappable.
    private func assertBoxAboveKeyboard(
        _ box: XCUIElement, save: XCUIElement, maxGap: CGFloat?, _ label: String
    ) {
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10), "\(label): the keyboard comes up")
        Thread.sleep(forTimeInterval: 1.5) // the sheet or card settles
        shot(label)
        XCTAssertLessThanOrEqual(box.frame.maxY, keyboard.frame.minY, "\(label): the box ends above the keyboard")
        if let maxGap {
            XCTAssertLessThanOrEqual(
                keyboard.frame.minY - box.frame.maxY, maxGap, "\(label): the box reaches down to the keyboard"
            )
        }
        XCTAssertGreaterThanOrEqual(box.frame.height, 60, "\(label): the box keeps about 3 lines")
        XCTAssertTrue(save.isHittable, "\(label): Save is tappable")
    }

    private func highlightThenAddNote(atNormalizedY dy: CGFloat, label: String) {
        openEPUB()
        let coord = app.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: dy))
        coord.press(forDuration: 1.2)
        let swatch = app.buttons["Yellow highlight"]
        XCTAssertTrue(swatch.waitForHittable(timeout: 5))
        swatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["selectionPopover"].waitForDisappearance(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        coord.tap()
        let add = app.buttons["highlightPopoverAddNote"]
        XCTAssertTrue(add.waitForHittable(timeout: 5))
        add.tap()
        let editor = app.descendants(matching: .any)["highlightPopoverNoteEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        assertBoxAboveKeyboard(
            editor, save: app.buttons["highlightPopoverEditSave"], maxGap: nil, label
        )
    }

    func test_cardNote_highPassage() { highlightThenAddNote(atNormalizedY: 0.26, label: "card-high") }
    func test_cardNote_midPassage() { highlightThenAddNote(atNormalizedY: 0.5, label: "card-mid") }
    func test_cardNote_lowPassage() { highlightThenAddNote(atNormalizedY: 0.46, label: "card-low") }

    func test_selectionMenuNoteSheet() {
        openEPUB()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.5)).press(forDuration: 1.2)
        let note = app.buttons["Note"]
        XCTAssertTrue(note.waitForHittable(timeout: 5))
        note.tap()
        let editor = app.descendants(matching: .any)["addNoteTextEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        assertBoxAboveKeyboard(editor, save: app.buttons["addNoteSave"], maxGap: 70, "epub-note-sheet")
    }
}

@MainActor
final class Task0241PDFNoteBoxAboveKeyboardTests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--seed-reader-render", "--perf-seed-pdf"]
        app.launch()
    }

    override func tearDownWithError() throws {
        app?.terminate()
        app = nil
    }

    private func openPDF() {
        let book = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'bookCard_' AND label CONTAINS 'Performance PDF'"
        )).firstMatch
        XCTAssertTrue(book.waitForHittable(timeout: 30), "PDF card")
        book.tap()
        let container = app.descendants(matching: .any)[AccessibilityID.pdfReaderContainer].firstMatch
        XCTAssertTrue(container.waitForExistence(timeout: 30), "PDF reader")
        let back = app.buttons[AccessibilityID.readerBackButton]
        if back.waitForHittable(timeout: 3) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(back.waitForDisappearance(timeout: 5))
        }
    }

    /// `boxGap`: the card sheet puts its Cancel/Save row between the box and the keyboard.
    private func check(_ box: XCUIElement, save: XCUIElement, _ label: String, boxGap: CGFloat = 70) {
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10), "\(label): the keyboard comes up")
        Thread.sleep(forTimeInterval: 1.5)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = label
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertLessThanOrEqual(box.frame.maxY, keyboard.frame.minY, "\(label): the box ends above the keyboard")
        XCTAssertLessThanOrEqual(keyboard.frame.minY - box.frame.maxY, boxGap, "\(label): the box reaches down to the keyboard")
        XCTAssertGreaterThanOrEqual(box.frame.height, 60, "\(label): the box keeps about 3 lines")
        XCTAssertTrue(save.isHittable, "\(label): Save is tappable")
    }

    func test_pdfHighlightSheetNote() {
        openPDF()
        let coord = app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.4))
        coord.press(forDuration: 1.2)
        let swatch = app.buttons["Yellow highlight"]
        XCTAssertTrue(swatch.waitForHittable(timeout: 5), "PDF selection menu")
        swatch.tap()
        Thread.sleep(forTimeInterval: 1)
        coord.tap()
        let add = app.buttons["highlightPopoverAddNote"]
        XCTAssertTrue(add.waitForHittable(timeout: 5))
        add.tap()
        let editor = app.descendants(matching: .any)["highlightPopoverNoteEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        check(editor, save: app.buttons["highlightPopoverEditSave"], "pdf-highlight-sheet", boxGap: 120)
    }

    func test_pdfSelectionMenuNoteSheet() {
        openPDF()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.4)).press(forDuration: 1.2)
        let note = app.buttons["Note"]
        XCTAssertTrue(note.waitForHittable(timeout: 5), "PDF selection menu")
        note.tap()
        let editor = app.descendants(matching: .any)["pdfNoteTextEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        check(editor, save: app.buttons["pdfNoteSaveButton"], "pdf-note-sheet")
    }
}
