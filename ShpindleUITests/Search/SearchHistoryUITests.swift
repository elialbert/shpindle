// Task 0162: search -> close -> reopen -> query listed -> tap -> results shown.
import XCTest

@MainActor
final class SearchHistoryUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = launchApp(seed: .epubFixture, resetPreferences: true)
    }

    override func tearDownWithError() throws { app = nil }

    private func openSearch() {
        let b = app.buttons[AccessibilityID.readerSearchButton]
        if !b.waitForHittable(timeout: 3) { _ = showReaderHUD(in: app) }
        XCTAssertTrue(b.waitForHittable(timeout: 10))
        b.tap()
        XCTAssertTrue(app.otherElements[AccessibilityID.searchSheet].waitForExistence(timeout: 5))
    }

    func testRecentSearchListedAfterReopenAndTapRunsIt() {
        tapFirstBook(in: app)
        XCTAssertTrue(showReaderHUD(in: app))
        openSearch()

        let field = app.textFields[AccessibilityID.searchTextField]
        XCTAssertTrue(field.waitForExistence(timeout: 45))
        field.tap()
        field.typeText("paragraph\n")   // return key = submit, records it
        let result = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'searchResult_'")
        ).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 45))

        app.buttons[AccessibilityID.searchCancelButton].tap()
        openSearch()
        // The view model outlives the sheet, so the last query/results are still
        // showing on reopen (existing behaviour); empty the field to see history.
        let clear = app.buttons[AccessibilityID.searchClearButton]
        XCTAssertTrue(clear.waitForExistence(timeout: 10))
        clear.tap()

        let row = app.buttons["searchHistoryRow"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "query should be listed on reopen")
        row.tap()
        XCTAssertTrue(
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'searchResult_'"))
                .firstMatch.waitForExistence(timeout: 45),
            "tapping the recent search should run it"
        )
        XCTAssertFalse(app.buttons["searchHistoryRow"].exists, "history hides once the field has text")
    }

    /// Submits `text` in the open search sheet, then empties the field to show the history.
    private func submitQueryThenShowHistory(_ text: String) {
        let field = app.textFields[AccessibilityID.searchTextField]
        XCTAssertTrue(field.waitForExistence(timeout: 45))
        field.tap()
        field.typeText("\(text)\n")
        let clear = app.buttons[AccessibilityID.searchClearButton]
        XCTAssertTrue(clear.waitForExistence(timeout: 10))
        clear.tap()
    }

    private func swipeDelete(_ row: XCUIElement) {
        XCTAssertTrue(row.waitForHittable(timeout: 10), "history row to swipe")
        row.swipeLeft()
        let delete = app.buttons["Delete"].firstMatch
        XCTAssertTrue(delete.waitForHittable(timeout: 10), "swipe should reveal Delete")
        delete.tap()
    }

    /// Task 0213: swipe a recent search left and delete it; it stays gone after the sheet is
    /// closed and reopened; deleting the last row falls back to the prompt; the book stays open.
    func testSwipeDeletesRecentSearchesAndTheBookRemains() {
        tapFirstBook(in: app)
        XCTAssertTrue(showReaderHUD(in: app))
        openSearch()
        submitQueryThenShowHistory("paragraph")
        submitQueryThenShowHistory("chapter")

        let rows = app.buttons.matching(identifier: "searchHistoryRow")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(rows.count, 2, "both queries should be listed")
        let first = rows.element(boundBy: 0)
        let removedLabel = first.label
        swipeDelete(first)

        XCTAssertTrue(app.buttons["searchHistoryRow"].waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 1, "swiped row should be gone")
        XCTAssertNotEqual(rows.firstMatch.label, removedLabel, "the other row should remain")

        // Persisted: closing and reopening the sheet still lists one row.
        app.buttons[AccessibilityID.searchCancelButton].tap()
        openSearch()
        let clear = app.buttons[AccessibilityID.searchClearButton]
        if clear.waitForExistence(timeout: 5) { clear.tap() }
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(rows.count, 1, "deletion should survive reopening the sheet")

        // The last row: deleting it leaves no history list.
        swipeDelete(rows.firstMatch)
        XCTAssertTrue(app.buttons["searchHistoryRow"].waitForDisappearance(timeout: 10), "last row should be gone")
        XCTAssertFalse(app.otherElements["searchHistoryList"].exists)
        XCTAssertTrue(app.textFields[AccessibilityID.searchTextField].exists, "search sheet stays usable")

        // The book remains: leave search and the reader is still showing it.
        app.buttons[AccessibilityID.searchCancelButton].tap()
        XCTAssertTrue(showReaderHUD(in: app))
        XCTAssertTrue(app.buttons[AccessibilityID.readerBackButton].waitForHittable(timeout: 10), "book still open")
        app.buttons[AccessibilityID.readerBackButton].tap()
        let book = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bookCard_' OR identifier BEGINSWITH 'bookRow_'")).firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 10), "the book is still in the library")
    }
}
