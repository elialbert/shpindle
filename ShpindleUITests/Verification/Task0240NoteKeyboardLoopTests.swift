// Purpose: Task 0240 — the note keyboard must come up and stay up when a note is added to a
// highlight from the highlight card, wherever the highlight sits on the page. On a phone the
// card under a low highlight bounced, never took taps and the keyboard never stayed.
//
// @coordinates-with: HighlightActionCardView.swift, UIKitHighlightPopoverPresenter.swift,
//   NoteFieldAutoFocus.swift

import XCTest

@MainActor
final class Task0240NoteKeyboardLoopTests: XCTestCase {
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

    /// Highlights a line at `dy` (fraction of the screen height) and returns its coordinate.
    private func highlight(atNormalizedY dy: CGFloat) -> XCUICoordinate {
        let coord = app.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: dy))
        coord.press(forDuration: 1.2)
        let swatch = app.buttons["Yellow highlight"]
        XCTAssertTrue(swatch.waitForHittable(timeout: 5))
        swatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["selectionPopover"].waitForDisappearance(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        return coord
    }

    /// The card's note editor took the keyboard: it comes up, stays up, the card holds still,
    /// and the field and its Save are above the keyboard. `surface` is the anchored card or,
    /// where the reader routes the editor there (the Highlights sheet's Edit), the bottom sheet.
    private func assertKeyboardStaysForEditor(surface: String = "highlightPopoverCard") -> XCUIElement {
        let cardView = app.descendants(matching: .any)[surface]
        let editor = app.descendants(matching: .any)["highlightPopoverNoteEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10), "the note keyboard comes up")
        Thread.sleep(forTimeInterval: 1) // the card settles where it fits
        // A show/hide loop drops the keyboard within a second or two; sample for 3 s.
        var frames: [CGRect] = []
        for _ in 0..<6 {
            Thread.sleep(forTimeInterval: 0.5)
            XCTAssertTrue(keyboard.exists, "the note keyboard stays up")
            frames.append(cardView.frame)
        }
        XCTAssertEqual(Set(frames.map { "\($0)" }).count, 1, "the card holds still: \(frames)")
        let save = app.buttons["highlightPopoverEditSave"]
        XCTAssertLessThanOrEqual(editor.frame.maxY, keyboard.frame.minY, "the note field is above the keyboard")
        XCTAssertLessThanOrEqual(save.frame.maxY, keyboard.frame.minY, "Save is above the keyboard")
        return editor
    }

    /// Types into the focused card editor, saves, and checks the note was kept.
    private func typeAndSave(_ editor: XCUIElement, text: String, reopenAt coord: XCUICoordinate) {
        editor.typeText(text)
        XCTAssertTrue((editor.value as? String ?? "").contains(text), "typed text lands in the field")
        app.buttons["highlightPopoverEditSave"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForDisappearance(timeout: 5), "Save closes the keyboard")
        let saved = app.buttons["highlightPopoverReadingNote"]
        if !saved.waitForExistence(timeout: 3) {
            coord.tap()
        }
        XCTAssertTrue(saved.waitForExistence(timeout: 5), "the note saved")
        XCTAssertTrue(saved.label.contains(text), "saved note text: \(saved.label)")
    }

    /// A mid-page highlight: the card opens under it, where the keyboard will be. Before 0240
    /// the keyboard never stayed (the card bounced); its Save was then under the keyboard.
    func test_noteFromCard_midPageHighlight_keyboardStaysAndSaves() {
        openEPUB()
        let coord = highlight(atNormalizedY: 0.5)
        coord.tap()
        let add = app.buttons["highlightPopoverAddNote"]
        XCTAssertTrue(add.waitForHittable(timeout: 5))
        add.tap()
        let editor = assertKeyboardStaysForEditor()
        typeAndSave(editor, text: "mid note", reopenAt: coord)
    }

    /// The Highlights sheet's Edit opens the note editor already editing (in the bottom sheet).
    func test_noteFromHighlightsSheetEdit_keyboardStaysAndSaves() {
        openEPUB()
        let coord = highlight(atNormalizedY: 0.5)
        let notes = app.buttons[AccessibilityID.readerAnnotationsButton]
        if !notes.waitForHittable(timeout: 2) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
        }
        XCTAssertTrue(notes.waitForHittable(timeout: 10))
        notes.tap()
        XCTAssertTrue(app.otherElements[AccessibilityID.highlightsSheet].waitForExistence(timeout: 5))
        let filter = app.buttons[AccessibilityID.highlightsSheetFilterHighlights]
        if filter.waitForHittable(timeout: 3) { filter.tap() }
        let more = app.buttons["notesRowMoreButton"].firstMatch
        XCTAssertTrue(more.waitForHittable(timeout: 5))
        more.tap()
        // The menu's container identifier shadows its items' own, so find Edit by label.
        let edit = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Edit note'")).firstMatch
        XCTAssertTrue(edit.waitForHittable(timeout: 5), "the row menu's Edit note")
        edit.tap()
        let editor = assertKeyboardStaysForEditor(surface: "highlightPopoverSheet")
        typeAndSave(editor, text: "sheet note", reopenAt: coord)
    }

    /// The selection menu's Note (AddNoteSheet): the keyboard comes up and stays, and the note saves.
    func test_noteFromSelectionMenu_keyboardStaysAndSaves() {
        openEPUB()
        let coord = app.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.5))
        coord.press(forDuration: 1.2)
        let note = app.buttons["Note"]
        XCTAssertTrue(note.waitForHittable(timeout: 5))
        note.tap()
        let editor = app.descendants(matching: .any)["addNoteTextEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10), "the note keyboard comes up")
        for _ in 0..<6 {
            Thread.sleep(forTimeInterval: 0.5)
            XCTAssertTrue(keyboard.exists, "the note keyboard stays up")
        }
        editor.typeText("menu note")
        XCTAssertTrue((editor.value as? String ?? "").contains("menu note"), "typed text lands in the field")
        app.buttons["addNoteSave"].tap()
        XCTAssertTrue(editor.waitForDisappearance(timeout: 5), "Save closes the sheet")
        coord.tap()
        let saved = app.buttons["highlightPopoverReadingNote"]
        XCTAssertTrue(saved.waitForExistence(timeout: 5), "the note saved on a new highlight")
        XCTAssertTrue(saved.label.contains("menu note"), "saved note text: \(saved.label)")
    }
}

/// Task 0240 on a PDF: a PDF highlight's actions open in the bottom sheet (not the anchored
/// card); adding a note there must raise and keep the keyboard too.
@MainActor
final class Task0240PDFNoteKeyboardTests: XCTestCase {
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

    func test_pdfNoteFromHighlightActions_keyboardStaysAndSaves() {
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
        // A word low in the first page's text block (it ends near 46% of the screen), where a
        // card opened below it would meet the keyboard.
        let coord = app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.4))
        coord.press(forDuration: 1.2)
        let swatch = app.buttons["Yellow highlight"]
        XCTAssertTrue(swatch.waitForHittable(timeout: 5), "PDF selection menu")
        swatch.tap()
        Thread.sleep(forTimeInterval: 1)
        coord.tap()
        let card = app.descendants(matching: .any)["highlightPopoverSheet"]
        XCTAssertTrue(card.waitForExistence(timeout: 5), "PDF highlight actions")
        let add = app.buttons["highlightPopoverAddNote"]
        XCTAssertTrue(add.waitForHittable(timeout: 5))
        add.tap()
        let editor = app.descendants(matching: .any)["highlightPopoverNoteEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10), "the note keyboard comes up")
        Thread.sleep(forTimeInterval: 1)
        var frames: [CGRect] = []
        for _ in 0..<6 {
            Thread.sleep(forTimeInterval: 0.5)
            XCTAssertTrue(keyboard.exists, "the note keyboard stays up")
            frames.append(card.frame)
        }
        XCTAssertEqual(Set(frames.map { "\($0)" }).count, 1, "the sheet holds still: \(frames)")
        let save = app.buttons["highlightPopoverEditSave"]
        XCTAssertLessThanOrEqual(save.frame.maxY, keyboard.frame.minY, "Save is above the keyboard")
        editor.typeText("pdf note")
        XCTAssertTrue((editor.value as? String ?? "").contains("pdf note"), "typed text lands in the field")
        save.tap()
        XCTAssertTrue(keyboard.waitForDisappearance(timeout: 5), "Save closes the keyboard")
        let saved = app.buttons["highlightPopoverReadingNote"]
        XCTAssertTrue(saved.waitForExistence(timeout: 5), "the note saved")
        XCTAssertTrue(saved.label.contains("pdf note"), "saved note text: \(saved.label)")
    }

    /// The PDF selection menu's Note (its own note sheet): the keyboard comes up by itself and
    /// stays. Before 0240 the field's focus state lived outside the sheet and never reached it.
    func test_pdfNoteFromSelectionMenu_keyboardStays() {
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
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.4)).press(forDuration: 1.2)
        let note = app.buttons["Note"]
        XCTAssertTrue(note.waitForHittable(timeout: 5), "PDF selection menu")
        note.tap()
        let editor = app.descendants(matching: .any)["pdfNoteTextEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10), "the note keyboard comes up")
        for _ in 0..<6 {
            Thread.sleep(forTimeInterval: 0.5)
            XCTAssertTrue(keyboard.exists, "the note keyboard stays up")
        }
        editor.typeText("pdf menu note")
        XCTAssertTrue((editor.value as? String ?? "").contains("pdf menu note"), "typed text lands in the field")
    }
}
