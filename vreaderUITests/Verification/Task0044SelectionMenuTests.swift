// Purpose: Task 0044 — the selection menu sits clear of the selection, comes
// back after the selection is dragged, and its Copy action confirms and
// dismisses. EPUB (Readium) and PDF.
//
// @coordinates-with: SelectionPopoverPresenter.swift, SelectionMenuState.swift

import XCTest

@MainActor
final class Task0044SelectionMenuTests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    override func tearDownWithError() throws {
        app = nil
    }

    private func openFirstBook() {
        let card = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")
        ).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20), "seeded book card should exist")
        let back = app.buttons[AccessibilityID.readerBackButton]
        for _ in 0..<3 {
            if card.exists { card.tap() }
            if back.waitForExistence(timeout: 15) { break }
        }
        XCTAssertTrue(back.waitForExistence(timeout: 5), "reader should open")
    }

    private func attachScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "task0044-\(name)"; shot.lifetime = .keepAlways; add(shot)
    }

    /// The menu's controls must not cover `point`, where the selection is.
    private func assertMenuClear(of point: CGPoint, _ message: String) {
        let top = app.buttons["Yellow highlight"].frame.minY
        let bottom = app.buttons["selectionPopoverCopy"].frame.maxY
        XCTAssertTrue(point.y < top - 20 || point.y > bottom + 20,
                      "\(message): selection y=\(point.y), menu \(top)...\(bottom)")
    }

    private func copyAndAssertDismissed() {
        app.buttons["selectionPopoverCopy"].tap()
        let toast = app.descendants(matching: .any)["selectionCopiedToast"].firstMatch
        XCTAssertTrue(toast.waitForExistence(timeout: 3), "Copy should confirm")
        XCTAssertTrue(app.buttons["selectionPopoverCopy"].waitForDisappearance(timeout: 3),
                      "Copy should dismiss the menu")
        attachScreenshot("copied")
    }

    func test_epub_menuClearOfSelection_returnsAfterDrag_andCopies() {
        app = launchApp(seed: .epubFixture, resetPreferences: true)
        openFirstBook()
        XCTAssertTrue(
            app.buttons[AccessibilityID.readerSettingsButton].waitForExistence(timeout: 20))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons[AccessibilityID.readerBackButton].waitForDisappearance(timeout: 5))
        let paragraph = app.webViews.staticTexts.element(boundBy: 1)
        XCTAssertTrue(paragraph.waitForHittable(timeout: 45))

        let start = paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.12))
        start.press(forDuration: 1.2)
        let copy = app.buttons["selectionPopoverCopy"]
        XCTAssertTrue(copy.waitForHittable(timeout: 5), "menu should offer Copy")
        assertMenuClear(of: start.screenPoint, "menu covers the selection")
        attachScreenshot("epub-menu")

        // Drag on from the selected word (the loupe/handle gesture) and release.
        let end = start.withOffset(CGVector(dx: 120, dy: 60))
        start.press(forDuration: 0.8, thenDragTo: end)
        XCTAssertTrue(copy.waitForHittable(timeout: 5), "menu should return after a drag")
        attachScreenshot("epub-menu-after-drag")

        copyAndAssertDismissed()
    }

    func test_pdf_menuClearOfSelection_andCopies() throws {
        app = launchApp(seed: .empty, resetPreferences: true)
        app.open(try XCTUnwrap(URL(string: "vreader-debug://seed?fixture=multi-page-pdf")))
        openFirstBook()
        let page = app.descendants(matching: .any)["pdfReaderContainer"].firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 2)
        attachScreenshot("pdf-page")

        // A word in the page body (the fixture page is solid text).
        let point = app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        point.press(forDuration: 1.2)
        let copy = app.buttons["selectionPopoverCopy"]
        XCTAssertTrue(copy.waitForHittable(timeout: 5), "menu should offer Copy")
        XCTAssertFalse(app.buttons["selectionPopoverRead"].exists, "PDF keeps Copy and Note only")
        assertMenuClear(of: point.screenPoint, "menu covers the selection")
        let card = app.otherElements["selectionPopover"].frame
        let scrubber = app.otherElements["readingProgressScrubber"].frame
        XCTAssertLessThanOrEqual(card.maxY, scrubber.minY, "menu covers the progress bar")
        attachScreenshot("pdf-menu")

        // Closed with ✕, the menu stays closed when the page scrolls.
        app.buttons["selectionPopoverClose"].tap()
        XCTAssertTrue(copy.waitForDisappearance(timeout: 3))
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.65))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -150)))
        XCTAssertFalse(copy.waitForExistence(timeout: 3), "scrolling brought the closed menu back")

        point.press(forDuration: 1.2)
        XCTAssertTrue(copy.waitForHittable(timeout: 5), "a new selection should show the menu")

        copyAndAssertDismissed()
    }
}
