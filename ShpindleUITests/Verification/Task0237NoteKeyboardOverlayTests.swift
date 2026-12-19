// Purpose: Task 0237 — the note keyboard floats over the reader. Adding or editing a
// note on a highlighted EPUB page must not move or reflow the page: the highlighted
// paragraph's frame is the same with the keyboard up as before, and after Save.
//
// @coordinates-with: ReaderContainerView.swift, NoteFieldAutoFocus.swift

import XCTest

@MainActor
final class Task0237NoteKeyboardOverlayTests: XCTestCase {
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
    }

    private func attachScreenshot(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    func test_noteKeyboard_doesNotMoveTheHighlightedPage() {
        openEPUB()
        let back = app.buttons[AccessibilityID.readerBackButton]
        if back.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(back.waitForDisappearance(timeout: 5))
        }
        let para = app.webViews.staticTexts.element(boundBy: 1)
        XCTAssertTrue(para.waitForExistence(timeout: 10))
        let f = para.frame
        let dy = (f.minY + min(14, f.height * 0.5)) / app.frame.height
        let coord = app.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: dy))
        coord.press(forDuration: 1.2)
        let swatch = app.buttons["Yellow highlight"]
        XCTAssertTrue(swatch.waitForHittable(timeout: 5))
        swatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["selectionPopover"].waitForDisappearance(timeout: 5))
        Thread.sleep(forTimeInterval: 1)

        let before = para.frame
        let webBefore = app.webViews.firstMatch.frame
        coord.tap()
        XCTAssertTrue(app.descendants(matching: .any)["highlightPopoverCard"].waitForExistence(timeout: 5))
        let add = app.buttons["highlightPopoverAddNote"]
        XCTAssertTrue(add.waitForHittable(timeout: 5))
        add.tap()
        let editor = app.descendants(matching: .any)["highlightPopoverNoteEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        editor.typeText("floating")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(app.webViews.firstMatch.frame, webBefore, "the page view keeps its frame")
        XCTAssertEqual(para.frame, before, "the highlighted text stays where it was")
        XCTAssertTrue(editor.isHittable, "the note field stays reachable above the keyboard")
        attachScreenshot("note-keyboard-epub")

        app.buttons["highlightPopoverEditSave"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForDisappearance(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(para.frame, before, "saving causes no reflow")
    }
}
