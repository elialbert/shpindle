// Purpose: Task 0014 — XCUITest verification for removing and editing
// highlights and notes on the Readium EPUB engine, plus tap-conflict guards
// across left/centre/right zones and card dismissal.
//
// @coordinates-with: ReadiumDecorationHighlightAdapter.swift,
//   ReadiumReaderCoordinator.swift, ReaderTapZoneRouter.swift,
//   HighlightActionCardView.swift, HighlightPopoverModifierBody.swift,
//   HighlightsSheet.swift, HighlightsSheet+Delete.swift

import XCTest

@MainActor
final class Task0014RemoveHighlightsNotesTests: XCTestCase {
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
        XCTAssertTrue(app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 45))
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

    /// Returns a normalized coordinate inside paragraph `index` at horizontal fraction `dx`
    /// and vertical offset `yInset` points from the paragraph top.
    private func paragraphCoord(index: Int = 1, dx: CGFloat, yInset: CGFloat = 14) -> XCUICoordinate {
        let para = app.webViews.staticTexts.element(boundBy: index)
        XCTAssertTrue(para.waitForExistence(timeout: 10), "paragraph \(index) should exist")
        let f = para.frame
        let dy = (f.minY + min(yInset, f.height * 0.5)) / app.frame.height
        return app.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: dy))
    }

    /// Long-presses at `coord` and taps `colorLabel` to create a highlight.
    private func createHighlight(at coord: XCUICoordinate, colorLabel: String = "Yellow highlight") {
        dismissReaderChromeIfVisible()
        coord.press(forDuration: 1.2)
        let selCard = app.descendants(matching: .any)["selectionPopover"]
        XCTAssertTrue(selCard.waitForExistence(timeout: 5), "selectionPopover should appear")
        let swatch = app.buttons[colorLabel]
        XCTAssertTrue(swatch.waitForHittable(timeout: 5), "\(colorLabel) should be hittable")
        swatch.tap()
        XCTAssertTrue(selCard.waitForDisappearance(timeout: 5), "selectionPopover should close")
        Thread.sleep(forTimeInterval: 1.0)
    }

    private func openHighlightCard(at coord: XCUICoordinate) -> XCUIElement {
        dismissReaderChromeIfVisible()
        coord.tap()
        let card = app.descendants(matching: .any)["highlightPopoverCard"]
        XCTAssertTrue(card.waitForExistence(timeout: 5), "highlightPopoverCard should open on tap")
        return card
    }

    private func dismissReaderChromeIfVisible() {
        let back = app.buttons[AccessibilityID.readerBackButton]
        guard back.exists else { return }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(back.waitForDisappearance(timeout: 5))
    }

    private func openAnnotationsSheet(filterID: String) -> XCUIElement {
        let notes = app.buttons[AccessibilityID.readerAnnotationsButton]
        if !notes.waitForHittable(timeout: 2) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(notes.waitForHittable(timeout: 10), "Notes button should be hittable")
        notes.tap()
        let panel = app.otherElements[AccessibilityID.highlightsSheet]
        XCTAssertTrue(panel.waitForExistence(timeout: 5), "HighlightsSheet should open")
        let filter = app.buttons[filterID]
        if filter.waitForHittable(timeout: 3) { filter.tap() }
        return panel
    }

    private func closeAnnotationsSheet(_ panel: XCUIElement) {
        let grabber = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.49))
        grabber.press(forDuration: 0.1, thenDragTo:
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
        if !panel.waitForDisappearance(timeout: 3) {
            let close = app.buttons["Close"]
            if close.exists && close.isHittable { close.tap() }
            XCTAssertTrue(panel.waitForDisappearance(timeout: 5), "HighlightsSheet should close")
        }
    }

    private func saveTaskScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "task0014-\(name)"; shot.lifetime = .keepAlways; add(shot)
        let dir = URL(fileURLWithPath: "/Users/elialbert/factory-wt/vreader-0014/.task-screens")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? app.screenshot().pngRepresentation.write(to: dir.appendingPathComponent("\(name).png"))
    }

    // MARK: - 1. Recolour persists after reopen

    func test_tapHighlight_recolor_persistsAfterReopen() {
        openEPUB()
        let coord = paragraphCoord(index: 1, dx: 0.22, yInset: 14)
        createHighlight(at: coord, colorLabel: "Yellow highlight")

        let card = openHighlightCard(at: coord)
        let removeBtn = app.buttons["highlightPopoverDelete"]
        XCTAssertTrue(removeBtn.waitForExistence(timeout: 3), "Remove highlight button should exist")
        XCTAssertEqual(removeBtn.label, "Remove highlight")
        saveTaskScreenshot("card-without-note")

        let pink = app.buttons["highlightPopoverColor-pink"]
        XCTAssertTrue(pink.waitForHittable(timeout: 3), "Pink swatch should be hittable")
        pink.tap()
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertTrue(pink.isSelected, "Pink swatch should be marked selected after tap")

        app.buttons["highlightPopoverClose"].tap()
        XCTAssertTrue(card.waitForDisappearance(timeout: 5), "card should close")

        reopenBook()
        let reopenedCard = openHighlightCard(at: paragraphCoord(index: 1, dx: 0.22, yInset: 14))
        let pinkAfterReopen = app.buttons["highlightPopoverColor-pink"]
        XCTAssertTrue(pinkAfterReopen.waitForExistence(timeout: 3))
        XCTAssertTrue(pinkAfterReopen.isSelected, "Recoloured pink swatch should persist after reopen")
        app.buttons["highlightPopoverClose"].tap()
        XCTAssertTrue(reopenedCard.waitForDisappearance(timeout: 5))
    }

    // MARK: - 2. Remove highlight (no note → immediate) gone after reopen

    func test_tapHighlight_removeHighlight_goneAfterReopen() {
        openEPUB()
        let coord = paragraphCoord(index: 1, dx: 0.22, yInset: 14)
        createHighlight(at: coord, colorLabel: "Yellow highlight")

        let card = openHighlightCard(at: coord)
        let removeBtn = app.buttons["highlightPopoverDelete"]
        XCTAssertTrue(removeBtn.waitForHittable(timeout: 3))
        removeBtn.tap()

        // No note → removes immediately without confirmation dialog.
        XCTAssertFalse(app.buttons["highlightPopoverConfirmDelete"].exists,
                       "Plain highlight without a note should remove without confirmation")
        XCTAssertTrue(card.waitForDisappearance(timeout: 5), "card should dismiss on remove")

        let panel = openAnnotationsSheet(filterID: AccessibilityID.highlightsSheetFilterHighlights)
        XCTAssertTrue(
            app.otherElements[AccessibilityID.highlightsEmptyState].waitForExistence(timeout: 5),
            "Highlights list should be empty immediately after removal"
        )
        closeAnnotationsSheet(panel)

        reopenBook()
        let panelAfter = openAnnotationsSheet(filterID: AccessibilityID.highlightsSheetFilterHighlights)
        XCTAssertTrue(
            app.otherElements[AccessibilityID.highlightsEmptyState].waitForExistence(timeout: 5),
            "Removed highlight should stay gone after reopen"
        )
        closeAnnotationsSheet(panelAfter)
    }

    // MARK: - 3. Add note → edit → Delete note → highlight survives reopen

    func test_cardNote_addEditDeleteNote_highlightSurvivesReopen() {
        openEPUB()
        let coord = paragraphCoord(index: 1, dx: 0.22, yInset: 14)
        createHighlight(at: coord, colorLabel: "Yellow highlight")

        let card = openHighlightCard(at: coord)
        let addNote = app.buttons["highlightPopoverAddNote"]
        XCTAssertTrue(addNote.waitForHittable(timeout: 3))
        addNote.tap()

        let editor = app.textViews["highlightPopoverNoteEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5), "note editor should appear")
        editor.tap()
        editor.typeText("First note")
        app.buttons["highlightPopoverEditSave"].tap()

        let readingNote = app.buttons["highlightPopoverReadingNote"]
        XCTAssertTrue(readingNote.waitForExistence(timeout: 5), "saved note should appear in reading mode")
        XCTAssertEqual(readingNote.label, "First note", "added note text should match exact saved string")

        let editNote = app.buttons["highlightPopoverEditNote"]
        let deleteNote = app.buttons["highlightPopoverDeleteNote"]
        XCTAssertTrue(editNote.waitForExistence(timeout: 5), "Edit button should appear on noted card")
        XCTAssertTrue(deleteNote.waitForExistence(timeout: 3), "Delete note button should appear on noted card")
        saveTaskScreenshot("card-with-note")

        // Edit the note.
        editNote.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        // Tap near bottom-right of the editor so the caret lands at the end of "First note".
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.9)).tap()
        editor.typeText(" updated")
        app.buttons["highlightPopoverEditSave"].tap()
        XCTAssertTrue(
            readingNote.waitForExistence(timeout: 5),
            "updated note should return to reading mode"
        )
        XCTAssertEqual(
            readingNote.label,
            "First note updated",
            "edited note text should preserve original text and reflect update"
        )

        // Close and reopen the book to verify the exact edited text persists.
        app.buttons["highlightPopoverClose"].tap()
        XCTAssertTrue(card.waitForDisappearance(timeout: 5))

        reopenBook()
        let reopenedCard = openHighlightCard(at: paragraphCoord(index: 1, dx: 0.22, yInset: 14))
        XCTAssertTrue(
            readingNote.waitForExistence(timeout: 5),
            "edited note should remain visible after reopening the book"
        )
        XCTAssertEqual(
            readingNote.label,
            "First note updated",
            "edited note text should match exact saved string after reopening"
        )

        // Delete note (confirms because note text would be lost).
        XCTAssertTrue(deleteNote.waitForHittable(timeout: 3))
        deleteNote.tap()
        let confirmDelete = app.buttons["highlightPopoverConfirmDelete"]
        XCTAssertTrue(confirmDelete.waitForHittable(timeout: 3),
                      "Delete note should ask for confirmation")
        confirmDelete.tap()

        // Highlight survives; card returns to empty note CTA.
        XCTAssertTrue(addNote.waitForExistence(timeout: 5),
                      "card should return to Add a note CTA after deleting the note")
        app.buttons["highlightPopoverClose"].tap()
        XCTAssertTrue(reopenedCard.waitForDisappearance(timeout: 5))

        reopenBook()
        let panel = openAnnotationsSheet(filterID: AccessibilityID.highlightsSheetFilterNotes)
        XCTAssertTrue(
            app.otherElements[AccessibilityID.highlightsEmptyState].waitForExistence(timeout: 5),
            "Notes filter should be empty after deleting the note"
        )
        app.buttons[AccessibilityID.highlightsSheetFilterHighlights].tap()
        let empty = app.otherElements[AccessibilityID.highlightsEmptyState]
        let gone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: empty
        )
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 5), .completed,
                       "Highlight should survive reopen after its note was deleted")
        closeAnnotationsSheet(panel)
    }

    // MARK: - 4. Delete in Notes list removes only the note

    func test_notesList_deleteRemovesNoteOnly() {
        openEPUB()
        let coord = paragraphCoord(index: 1, dx: 0.22, yInset: 14)
        createHighlight(at: coord, colorLabel: "Yellow highlight")

        let card = openHighlightCard(at: coord)
        app.buttons["highlightPopoverAddNote"].tap()
        let editor = app.textViews["highlightPopoverNoteEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("List delete note")
        app.buttons["highlightPopoverEditSave"].tap()
        XCTAssertTrue(app.buttons["highlightPopoverDeleteNote"].waitForExistence(timeout: 5))
        app.buttons["highlightPopoverClose"].tap()
        XCTAssertTrue(card.waitForDisappearance(timeout: 5))

        // Open Notes filter and left-swipe the highlight-backed note row.
        let panel = openAnnotationsSheet(filterID: AccessibilityID.highlightsSheetFilterNotes)
        let row = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'highlightCard-'")
        ).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "highlight-backed note row should appear in Notes filter")

        let rowFrame = row.frame
        let start = app.coordinate(withNormalizedOffset: CGVector(
            dx: (rowFrame.maxX - 30) / app.frame.width,
            dy: rowFrame.midY / app.frame.height
        ))
        let end = app.coordinate(withNormalizedOffset: CGVector(
            dx: (rowFrame.minX + 30) / app.frame.width,
            dy: rowFrame.midY / app.frame.height
        ))
        start.press(forDuration: 0.05, thenDragTo: end)

        let swipeDelete = app.buttons["notesSwipeDelete"]
        XCTAssertTrue(swipeDelete.waitForHittable(timeout: 5), "swipe Delete button should reveal")
        saveTaskScreenshot("list-swipe-action")

        swipeDelete.tap()
        let confirm = app.buttons["notesDeleteConfirm"]
        XCTAssertTrue(confirm.waitForHittable(timeout: 5), "deleting a note in Notes list should confirm")
        confirm.tap()

        // Notes filter is now empty...
        XCTAssertTrue(
            app.otherElements[AccessibilityID.highlightsEmptyState].waitForExistence(timeout: 5),
            "Notes filter should be empty after deleting the note"
        )

        // ...but Highlights filter still lists the highlight!
        app.buttons[AccessibilityID.highlightsSheetFilterHighlights].tap()
        let empty = app.otherElements[AccessibilityID.highlightsEmptyState]
        let gone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: empty
        )
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 5), .completed,
                       "Deleting a highlight's note in the Notes list must keep the highlight")
        closeAnnotationsSheet(panel)
    }

    // MARK: - 5. Tap conflict: left / centre / right zones + outside dismiss

    func test_tapHighlight_leftCentreRightZones_noPageTurnNoChromeToggle() {
        openEPUB()

        // Create three non-overlapping highlights on Chapter One:
        // left zone (dx=0.18), centre zone (dx=0.50), right zone (dx=0.74, "chapter").
        let leftCoord = paragraphCoord(index: 1, dx: 0.18, yInset: 14)
        let centreCoord = paragraphCoord(index: 1, dx: 0.50, yInset: 58)
        let rightCoord = paragraphCoord(index: 1, dx: 0.74, yInset: 14)

        createHighlight(at: leftCoord, colorLabel: "Yellow highlight")
        createHighlight(at: centreCoord, colorLabel: "Green highlight")
        createHighlight(at: rightCoord, colorLabel: "Blue highlight")

        let expectedHeading = "Chapter One"
        let zones: [(name: String, coord: XCUICoordinate, dismissDX: CGFloat)] = [
            ("left", leftCoord, 0.88),
            ("centre", centreCoord, 0.50),
            ("right", rightCoord, 0.88),
        ]

        for zone in zones {
            let chromeBefore = app.buttons[AccessibilityID.readerBackButton].exists
            let card = openHighlightCard(at: zone.coord)
            let headingAfterTap = app.webViews.staticTexts.firstMatch.label
            let chromeAfterTap = app.buttons[AccessibilityID.readerBackButton].exists

            XCTAssertEqual(headingAfterTap, expectedHeading,
                           "Tapping highlight in \(zone.name) zone must not turn the page")
            XCTAssertEqual(chromeAfterTap, chromeBefore,
                           "Tapping highlight in \(zone.name) zone must not toggle chrome")

            // Dismiss by tapping strictly outside the card frame (above bottom chrome).
            let cardFrame = card.frame
            let belowY = cardFrame.maxY + 36
            let dismissY = belowY < app.frame.height * 0.80
                ? belowY / app.frame.height
                : max(0.14, (cardFrame.minY - 36) / app.frame.height)
            app.coordinate(withNormalizedOffset: CGVector(dx: zone.dismissDX, dy: dismissY)).tap()
            XCTAssertTrue(card.waitForDisappearance(timeout: 5),
                          "Tapping outside should dismiss the card (\(zone.name))")
            Thread.sleep(forTimeInterval: 0.7)

            let headingAfterDismiss = app.webViews.staticTexts.firstMatch.label
            let chromeAfterDismiss = app.buttons[AccessibilityID.readerBackButton].exists
            XCTAssertEqual(headingAfterDismiss, expectedHeading,
                           "Dismissing card from \(zone.name) zone must not turn the page")
            XCTAssertEqual(chromeAfterDismiss, chromeBefore,
                           "Dismissing card from \(zone.name) zone must not toggle chrome")
        }

        // Also turn to Chapter Two and verify tapping a left-zone highlight
        // does not turn backward to Chapter One.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.65)).tap()
        let ch2Predicate = NSPredicate(format: "label == 'Chapter Two'")
        let ch2Expect = XCTNSPredicateExpectation(
            predicate: ch2Predicate, object: app.webViews.staticTexts.firstMatch
        )
        XCTAssertEqual(XCTWaiter().wait(for: [ch2Expect], timeout: 5), .completed,
                       "Normal right-zone tap after grace should turn to Chapter Two")

        let ch2Left = paragraphCoord(index: 1, dx: 0.18, yInset: 14)
        createHighlight(at: ch2Left, colorLabel: "Pink highlight")
        let ch2ChromeBefore = app.buttons[AccessibilityID.readerBackButton].exists
        let ch2Card = openHighlightCard(at: ch2Left)
        XCTAssertEqual(app.webViews.staticTexts.firstMatch.label, "Chapter Two",
                       "Left-zone highlight tap on Chapter Two must not turn back to Chapter One")
        XCTAssertEqual(app.buttons[AccessibilityID.readerBackButton].exists, ch2ChromeBefore,
                       "Left-zone highlight tap on Chapter Two must not toggle chrome")

        // Dismiss by tapping strictly outside in the left zone (must not turn back either!).
        let ch2DismissY = min(0.78, (ch2Card.frame.maxY + 36) / app.frame.height)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: ch2DismissY)).tap()
        XCTAssertTrue(ch2Card.waitForDisappearance(timeout: 5))
        Thread.sleep(forTimeInterval: 0.7)
        XCTAssertEqual(app.webViews.staticTexts.firstMatch.label, "Chapter Two",
                       "Left-zone outside dismiss on Chapter Two must not turn back to Chapter One")
    }
}
