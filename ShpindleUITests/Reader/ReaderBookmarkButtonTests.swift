// Task 0182: the reader's top-right bookmark button, end to end on the real UI.
// Tap saves a bookmark on the page on screen and fills the icon; the icon
// follows the page (turn away and back, reopen at another font size); the
// Bookmarks tab lists it and jumps to it; tapping the filled icon removes it.
//
// Runs on the render fixture (EPUB) and the generated performance PDF, so the
// page on screen is known from the render log. Waits are on the button's label
// ("Add bookmark" / "Remove bookmark"), never sleeps.
//
// @coordinates-with: ReaderRenderTestCase.swift, ReaderTopChrome.swift,
//   ReaderBookmarkController.swift

import XCTest

@MainActor
final class ReaderBookmarkButtonTests: ReaderRenderTestCase {
    private static let add = "Add bookmark"
    private static let remove = "Remove bookmark"

    private var bookmarkButton: XCUIElement { app.buttons["readerBookmarkButton"] }

    // MARK: - EPUB

    func testEPUBBookmarkFollowsThePageSurvivesReflowAndRemoves() throws {
        launch(position: "plain")
        openBook()
        turnForward("off the opening page")
        let marked = try currentPage()

        tapBookmark(expecting: Self.remove, "a tap on the outline icon saves a bookmark here")
        turnForward("away from the bookmark")
        assertBookmarkLabel(Self.add, "the next page has no bookmark")
        turnBack("onto the bookmark")
        assertBookmarkLabel(Self.remove, "back on the bookmarked page")
        XCTAssertEqual(try currentPage(), marked)
        XCTAssertEqual(bookmarkRowCount(), 1, "the Bookmarks tab lists it")

        // Reflow: a bigger font puts the bookmarked text on another page.
        closeBook()
        relaunch(fontSize: 26)
        openBook()
        assertBookmarkLabel(Self.remove, "reopened (bigger font) on the bookmarked text")
        turnForward("away after the reflow")
        turnForward("further away after the reflow")
        assertBookmarkLabel(Self.add, "two pages on")
        jumpToFirstBookmark()
        assertBookmarkLabel(Self.remove, "the Bookmarks tab jumps to the bookmarked page")

        tapBookmark(expecting: Self.add, "a tap on the filled icon removes it")
        XCTAssertEqual(bookmarkRowCount(), 0, "removed from the Bookmarks tab")
        closeBook()
        relaunch()
        openBook()
        assertBookmarkLabel(Self.add, "still removed after a reopen")
    }

    // MARK: - PDF

    func testPDFBookmarkFollowsThePageAndRemoves() {
        extraLaunchArguments = ["--perf-seed-pdf"]
        launch(position: "plain")
        openPDF()
        assertBookmarkLabel(Self.add, "a fresh PDF page has no bookmark")
        tapBookmark(expecting: Self.remove, "a tap saves a bookmark on this PDF page")
        XCTAssertEqual(bookmarkRowCount(), 1, "the Bookmarks tab lists it")

        turnPDF(forward: true)
        assertBookmarkLabel(Self.add, "the next PDF page has no bookmark")
        jumpToFirstBookmark()
        assertBookmarkLabel(Self.remove, "the Bookmarks tab jumps back to the bookmarked PDF page")
        // The Annotations sheet's Bookmarks chip lists it too and jumps the same way.
        turnPDF(forward: true)
        assertBookmarkLabel(Self.add, "turned away again")
        jumpFromAnnotationsBookmarksChip()
        assertBookmarkLabel(Self.remove, "the Annotations Bookmarks chip jumps back to the bookmarked PDF page")

        XCTAssertTrue(showReaderHUD(in: app, at: blankOffset()), "HUD")
        app.buttons[AccessibilityID.readerBackButton].tap()
        openPDF()
        assertBookmarkLabel(Self.remove, "reopened on the bookmarked PDF page")
        tapBookmark(expecting: Self.add, "a tap on the filled icon removes it")
        XCTAssertEqual(bookmarkRowCount(), 0, "removed from the Bookmarks tab")
    }

    // MARK: - Helpers

    private func openPDF(file: StaticString = #filePath, line: UInt = #line) {
        let card = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'bookCard_' AND label CONTAINS 'Performance PDF'"
        )).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 30), "PDF card", file: file, line: line)
        card.tap()
        let container = app.descendants(matching: .any)[AccessibilityID.pdfReaderContainer].firstMatch
        XCTAssertTrue(container.waitForExistence(timeout: 30), "PDF reader", file: file, line: line)
    }

    /// Taps the right or left page edge with the HUD down.
    private func turnPDF(forward: Bool) {
        hideHUD()
        point(screen.width * (forward ? 0.96 : 0.04), screen.height / 2).tap()
    }

    private func hideHUD() {
        let back = app.buttons[AccessibilityID.readerBackButton]
        guard back.isHittable else { return }
        app.coordinate(withNormalizedOffset: blankOffset()).tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == false"), object: back)
        _ = XCTWaiter.wait(for: [gone], timeout: 5)
    }

    private func tapBookmark(
        expecting label: String, _ why: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertTrue(showReaderHUD(in: app, at: blankOffset()), "HUD", file: file, line: line)
        XCTAssertTrue(bookmarkButton.waitForHittable(timeout: 10), "bookmark button", file: file, line: line)
        bookmarkButton.tap()
        assertBookmarkLabel(label, why, file: file, line: line)
    }

    private func assertBookmarkLabel(
        _ label: String, _ why: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        // Polled (not a once-a-second predicate wait), re-showing the HUD if a
        // tap or turn put it away: the label is only there while it is up.
        let deadline = Date().addingTimeInterval(15)
        var seen = ""
        repeat {
            if !bookmarkButton.isHittable { showReaderHUD(in: app, at: blankOffset(), timeout: 5) }
            if bookmarkButton.exists { seen = bookmarkButton.label }
            if seen == label { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        } while Date() < deadline
        XCTAssertEqual(seen, label, "\(why): bookmark button label", file: file, line: line)
        hideHUD()
    }

    private func openBookmarksTab(file: StaticString = #filePath, line: UInt = #line) {
        let contents = app.buttons[AccessibilityID.readerContentsButton]
        let tab = app.buttons[AccessibilityID.tocSheetBookmarksTab]
        // A tap while the HUD is fading can miss the button: retry.
        for _ in 0..<3 where !tab.isHittable {
            XCTAssertTrue(showReaderHUD(in: app, at: blankOffset()), "HUD", file: file, line: line)
            if contents.waitForHittable(timeout: 5) { contents.tap() }
            _ = tab.waitForHittable(timeout: 5)
        }
        XCTAssertTrue(tab.isHittable, "Bookmarks tab", file: file, line: line)
        tab.tap()
    }

    private var bookmarkRows: XCUIElementQuery {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'tocBookmarkRow-'"))
    }

    /// Opens the Bookmarks tab, counts its rows once the load is in, and closes it.
    private func bookmarkRowCount(file: StaticString = #filePath, line: UInt = #line) -> Int {
        openBookmarksTab(file: file, line: line)
        let empty = app.descendants(matching: .any)[AccessibilityID.bookmarkEmptyState]
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, !empty.exists, bookmarkRows.count == 0 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        let count = bookmarkRows.count
        app.buttons[AccessibilityID.sheetCloseButton].firstMatch.tap()
        waitForSheetToClose()
        return count
    }

    private func jumpToFirstBookmark(file: StaticString = #filePath, line: UInt = #line) {
        openBookmarksTab(file: file, line: line)
        let row = bookmarkRows.firstMatch
        XCTAssertTrue(row.waitForHittable(timeout: 10), "a bookmark row", file: file, line: line)
        // A tap while the sheet is still sliding up can miss the row: retry
        // while the sheet stays up.
        let tab = app.buttons[AccessibilityID.tocSheetBookmarksTab]
        // The row's middle (empty space between its text and chevron) must
        // take the tap: `tap()` aims at the element's centre.
        row.tap()
        waitForSheetToClose()
        XCTAssertFalse(tab.isHittable, "the bookmark row closes the sheet", file: file, line: line)
    }

    private func jumpFromAnnotationsBookmarksChip(file: StaticString = #filePath, line: UInt = #line) {
        let notes = app.buttons[AccessibilityID.readerAnnotationsButton]
        let chip = app.buttons[AccessibilityID.highlightsSheetFilterBookmarks]
        for _ in 0..<3 where !chip.isHittable {
            XCTAssertTrue(showReaderHUD(in: app, at: blankOffset()), "HUD", file: file, line: line)
            if notes.waitForHittable(timeout: 5) { notes.tap() }
            _ = chip.waitForHittable(timeout: 5)
        }
        XCTAssertTrue(chip.isHittable, "Bookmarks chip", file: file, line: line)
        chip.tap()
        let row = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'highlightsBookmarkRow-'")).firstMatch
        XCTAssertTrue(row.waitForHittable(timeout: 10), "a bookmark row under the chip", file: file, line: line)
        row.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == false"), object: chip)
        _ = XCTWaiter.wait(for: [gone], timeout: 5)
        XCTAssertFalse(chip.isHittable, "the bookmark row closes the sheet", file: file, line: line)
    }

    /// The sheet is gone once its tab can no longer be tapped (the sheet's own
    /// element can linger in the accessibility tree while it animates away).
    private func waitForSheetToClose() {
        let tab = app.buttons[AccessibilityID.tocSheetBookmarksTab]
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == false"), object: tab)
        _ = XCTWaiter.wait(for: [gone], timeout: 5)
    }
}
