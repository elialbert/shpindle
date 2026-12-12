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
}
