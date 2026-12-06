// Purpose: Task 0010 — regression for "text selection menu: highlight and note
// actions do nothing" on the Readium EPUB engine. Long-presses a word in the
// paged Readium reader, waits for the designed selection card, taps a
// highlight colour, and asserts the highlight was persisted (HighlightsSheet
// is no longer empty). A second test taps Note and asserts the note sheet opens.
//
// @coordinates-with: SelectionPopoverPresenter.swift, ReadiumEPUBHost+Highlights.swift,
//   ReadiumReaderCoordinator.swift, ReaderTapZoneRouter.swift

import XCTest

@MainActor
final class Task0010ReadiumSelectionMenuTests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = launchApp(
            seed: .epubFixture,
            resetPreferences: true,
            extraLaunchArguments: ["-com.vreader.featureFlags.readiumEPUBEngine", "YES"]
        )
    }

    override func tearDownWithError() throws {
        app = nil
    }

    // MARK: - Helpers

    private func openEPUB() {
        let card = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")
        ).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20), "seeded EPUB card should exist")
        let back = app.buttons[AccessibilityID.readerBackButton]
        for _ in 0..<3 {
            if card.exists { card.tap() }
            if back.waitForExistence(timeout: 15) { break }
        }
        XCTAssertTrue(back.waitForExistence(timeout: 5), "reader should open")
        XCTAssertTrue(
            app.buttons[AccessibilityID.readerSettingsButton].waitForExistence(timeout: 20),
            "reader chrome should mount once content loads"
        )
    }

    /// Long-presses a word near the top of the page and waits for the card.
    private func selectWord() -> XCUIElement {
        let back = app.buttons[AccessibilityID.readerBackButton]
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(back.waitForDisappearance(timeout: 5))
        let paragraph = app.webViews.staticTexts.element(boundBy: 1)
        XCTAssertTrue(paragraph.waitForHittable(timeout: 45))
        let start = paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.12))
        start.press(forDuration: 1.2)
        let card = app.descendants(matching: .any)["selectionPopover"]
        XCTAssertTrue(card.waitForExistence(timeout: 5),
                      "the designed selection card should appear after a long-press")
        return card
    }

    private func dumpTree(_ tag: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "task0010-\(tag)"; shot.lifetime = .keepAlways; add(shot)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "task0010-tree-\(tag)"; tree.lifetime = .keepAlways; add(tree)
    }

    /// Opens the Notes sheet on `filterID` and asserts it lists an entry.
    private func assertAnnotationListed(filterID: String, _ message: String) {
        let notes = app.buttons[AccessibilityID.readerAnnotationsButton]
        if !notes.waitForExistence(timeout: 2) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(notes.waitForHittable(timeout: 10), "Notes button should be hittable")
        notes.tap()
        let panel = app.otherElements[AccessibilityID.highlightsSheet]
        XCTAssertTrue(panel.waitForExistence(timeout: 5), "HighlightsSheet should open")
        let filter = app.buttons[filterID]
        if filter.waitForExistence(timeout: 3) { filter.tap() }
        let empty = app.otherElements[AccessibilityID.highlightsEmptyState]
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: empty)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 5), .completed, message)
        attachScreenshot("listed-\(filterID)")
        // Drag the sheet's grabber down (a plain swipeDown on the panel
        // scrolls its list instead of dismissing).
        let grabber = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.49))
        grabber.press(forDuration: 0.1, thenDragTo:
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
        XCTAssertTrue(panel.waitForDisappearance(timeout: 5), "HighlightsSheet should close")
    }

    private func attachScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "task0010-\(name)"; shot.lifetime = .keepAlways; add(shot)
    }

    private func reopenBook() {
        let back = app.buttons[AccessibilityID.readerBackButton]
        if !back.waitForHittable(timeout: 2) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(back.waitForHittable(timeout: 5), "reader back button should be hittable")
        back.tap()
        openEPUB()
    }

    // MARK: - Tests

    /// Pre-fix: the card closed on the colour tap but nothing was saved — the
    /// presenter's `onDismiss` cleared the Readium token cache before the
    /// deferred `.readerHighlightRequested` observer could resolve the token.
    func test_highlightColorTap_persistsHighlight_acrossReopen() {
        openEPUB()
        _ = selectWord()
        attachScreenshot("card")

        let yellow = app.buttons["Yellow highlight"]
        if !yellow.waitForHittable(timeout: 5) { dumpTree("yellow") }
        XCTAssertTrue(yellow.isHittable, "yellow swatch should be hittable")
        yellow.tap()

        XCTAssertTrue(
            app.descendants(matching: .any)["selectionPopover"].waitForDisappearance(timeout: 5),
            "the card should close after a colour tap"
        )
        Thread.sleep(forTimeInterval: 1)
        attachScreenshot("highlight-painted")
        assertAnnotationListed(
            filterID: AccessibilityID.highlightsSheetFilterHighlights,
            "a highlight should be persisted after tapping a colour in the selection card"
        )

        reopenBook()
        attachScreenshot("highlight-after-reopen")
        assertAnnotationListed(
            filterID: AccessibilityID.highlightsSheetFilterHighlights,
            "the highlight should still be listed after reopening the book"
        )
    }

    /// Pre-fix: tapping Note did nothing (same token-cache race as above).
    func test_noteTap_savesNote() {
        openEPUB()
        _ = selectWord()

        let note = app.buttons["Note"]
        if !note.waitForHittable(timeout: 5) { dumpTree("note") }
        XCTAssertTrue(note.isHittable, "Note action should be hittable")
        note.tap()

        let editor = app.descendants(matching: .any)["addNoteTextEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5),
                      "tapping Note in the selection card should open the add-note sheet")
        editor.tap()
        editor.typeText("task 0010 note")
        attachScreenshot("note-sheet")
        app.buttons["addNoteSave"].tap()
        XCTAssertTrue(editor.waitForDisappearance(timeout: 5), "note sheet should close on Save")

        assertAnnotationListed(
            filterID: AccessibilityID.highlightsSheetFilterNotes,
            "the saved note should be listed under Notes"
        )
    }
}
