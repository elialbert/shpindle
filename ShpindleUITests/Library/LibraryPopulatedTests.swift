// Purpose: Tests for library populated state layout and element presence.
// Verifies book items, view mode toggle, sort picker, grid/list switching,
// and sort menu options when books are seeded.
//
// @coordinates-with: LaunchHelper.swift, TestConstants.swift, LibraryView.swift,
//   BookCardView.swift, BookRowView.swift

import XCTest

@MainActor
final class LibraryPopulatedTests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = launchApp(seed: .books)
    }

    override func tearDownWithError() throws {
        app = nil
    }

    // MARK: - Element Presence

    /// Verifies the populated library shows book items and not the empty state.
    func testPopulatedStateShowsBooks() {
        let libraryView = app.otherElements[AccessibilityID.libraryView]
        XCTAssertTrue(
            libraryView.waitForExistence(timeout: 5),
            "Library view should appear"
        )

        // Empty state should NOT be visible
        let emptyState = app.otherElements[AccessibilityID.emptyLibraryState]
        XCTAssertFalse(emptyState.exists, "Empty state should not appear when books are seeded")
    }

    /// Verifies the view mode toggle exists inside the More menu.
    func testViewModeToggleExists() {
        openLibraryMoreMenu(in: app)
        let toggle = libraryViewModeMenuButton(in: app)
        XCTAssertTrue(
            toggle.waitForExistence(timeout: 3),
            "View mode toggle should exist inside the More menu"
        )
        XCTAssertTrue(
            ["List View", "Grid View"].contains(toggle.label),
            "View mode menu item should be 'List View' or 'Grid View', got '\(toggle.label)'"
        )
    }

    /// Verifies the nav bar renders Settings, Search, Shpindex library, and More,
    func testNavBarControls() {
        XCTAssertTrue(
            app.buttons[AccessibilityID.settingsToolbarButton].waitForHittable(timeout: 5),
            "Settings button should be hittable"
        )
        XCTAssertTrue(
            app.buttons[AccessibilityID.librarySearchToggleButton].waitForHittable(timeout: 5),
            "Search button should be hittable in a populated library"
        )
        let shpindex = app.buttons[AccessibilityID.shpindexLibraryButton]
        XCTAssertTrue(shpindex.waitForHittable(timeout: 5), "Shpindex library button should be hittable")
        XCTAssertEqual(shpindex.label, "Shpindex library")

        let more = app.buttons[AccessibilityID.libraryMoreMenuButton]
        XCTAssertTrue(more.waitForHittable(timeout: 5), "More menu button should be hittable")
        XCTAssertEqual(more.label, "More")

    }

    /// A query that matches nothing says so instead of showing a blank page (task 0234).
    func testSearchWithNoMatchesShowsNoResultsState() {
        let toggle = app.buttons[AccessibilityID.librarySearchToggleButton]
        XCTAssertTrue(toggle.waitForHittable(timeout: 5))
        toggle.tap()
        let field = app.textFields["librarySearchField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("zzqxnomatch")
        XCTAssertTrue(
            app.descendants(matching: .any).matching(identifier: "librarySearchNoResults").firstMatch
                .waitForExistence(timeout: 5),
            "No-results state should appear"
        )
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "library-search-no-results"
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["UPDATES_SHOT_DIR"] {
            try? shot.pngRepresentation.write(
                to: URL(fileURLWithPath: dir).appendingPathComponent("library-search-no-results.png"))
        }
    }

    /// Verifies the More menu exposes Import Books and List/Grid View.
    func testMoreMenuExposesSecondaryActions() {
        openLibraryMoreMenu(in: app)
        XCTAssertTrue(
            libraryImportBooksMenuButton(in: app).waitForHittable(timeout: 3),
            "Import Books should be hittable inside More menu"
        )
        XCTAssertTrue(
            libraryViewModeMenuButton(in: app).waitForHittable(timeout: 3),
            "List/Grid View toggle should be hittable inside More menu"
        )
    }

    /// Verifies tapping the Shpindex library nav button when signed out opens
    /// the existing Shpindex sign-in flow and dismisses cleanly via Done.
    func testShpindexButtonOpensSignInWhenSignedOut() {
        let shpindex = app.buttons[AccessibilityID.shpindexLibraryButton]
        XCTAssertTrue(shpindex.waitForHittable(timeout: 5))
        shpindex.tap()

        let navTitle = app.navigationBars["Shpindex Account"]
        XCTAssertTrue(
            navTitle.waitForExistence(timeout: 5),
            "Signed-out Shpindex tap should present the Shpindex Account sign-in flow"
        )
        XCTAssertTrue(
            app.buttons["Sign In"].waitForExistence(timeout: 3),
            "Sign In button should be visible in the signed-out Shpindex sheet"
        )

        let doneButton = app.buttons["Done"]
        XCTAssertTrue(doneButton.waitForHittable(timeout: 3))
        doneButton.tap()

        XCTAssertTrue(
            navTitle.waitForDisappearance(timeout: 5),
            "Shpindex sign-in sheet should dismiss after tapping Done"
        )
        XCTAssertTrue(
            app.otherElements[AccessibilityID.libraryView].waitForExistence(timeout: 5)
        )
    }

    /// Verifies the sort picker button exists.
    func testSortPickerExists() {
        let sortPicker = app.buttons[AccessibilityID.sortPicker]
        XCTAssertTrue(
            sortPicker.waitForExistence(timeout: 5),
            "Sort picker should exist in toolbar"
        )
    }

    /// Verifies grid mode shows BookCardView items.
    func testGridModeShowsCards() {
        let libraryView = app.otherElements[AccessibilityID.libraryView]
        XCTAssertTrue(libraryView.waitForExistence(timeout: 5))

        ensureLibraryGridMode(in: app)

        // Verify at least one book element exists in the scroll view
        let scrollViews = app.scrollViews
        XCTAssertTrue(scrollViews.firstMatch.waitForExistence(timeout: 5),
                       "Grid mode should show a scroll view with book cards")

        // Verify at least one book card element exists
        let cardPredicate = NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")
        let card = app.buttons.matching(cardPredicate).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5),
                       "At least one book card should exist in grid mode")
    }

    /// Verifies list mode shows BookRowView items.
    func testListModeShowsRows() {
        ensureLibraryListMode(in: app)

        // Verify list elements appear (SwiftUI List may be table or collectionView)
        let table = app.tables.firstMatch
        let collection = app.collectionViews.firstMatch
        let listFound = table.waitForExistence(timeout: 3) || collection.waitForExistence(timeout: 3)
        XCTAssertTrue(listFound,
                       "List mode should show a table/list with book rows")

        // Verify book rows exist via identifier pattern
        let rowPredicate = NSPredicate(format: "identifier BEGINSWITH 'bookRow_'")
        let row = app.buttons.matching(rowPredicate).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5),
                       "At least one book row should exist in list mode")
    }

    // MARK: - Interactions

    /// Verifies tapping the view mode item in the More menu switches between
    /// grid and list layouts and flips the menu label on subsequent open.
    func testViewModeToggleSwitchesLayout() {
        openLibraryMoreMenu(in: app)
        let toggle = libraryViewModeMenuButton(in: app)
        XCTAssertTrue(toggle.waitForHittable(timeout: 3))

        let initialLabel = toggle.label
        toggle.tap()
        XCTAssertTrue(
            toggle.waitForDisappearance(timeout: 3),
            "More menu should close after selecting view mode"
        )

        let expectedLabel = initialLabel == "List View" ? "Grid View" : "List View"
        openLibraryMoreMenu(in: app)
        let updatedToggle = libraryViewModeMenuButton(in: app)
        XCTAssertTrue(updatedToggle.waitForExistence(timeout: 3))
        XCTAssertEqual(
            updatedToggle.label, expectedLabel,
            "View mode menu label should change from '\(initialLabel)' to '\(expectedLabel)'"
        )
    }

    /// Verifies the sort picker shows all sort options when tapped.
    func testSortPickerShowsAllOptions() {
        let sortPicker = app.buttons[AccessibilityID.sortPicker]
        XCTAssertTrue(sortPicker.waitForHittable(timeout: 5))

        sortPicker.tap()

        // Verify sort options appear in the menu
        let titleOption = app.buttons["Title"]
        XCTAssertTrue(
            titleOption.waitForExistence(timeout: 3),
            "Sort menu should show 'Title' option"
        )

        let dateAddedOption = app.buttons["Date Added"]
        XCTAssertTrue(dateAddedOption.exists, "Sort menu should show 'Date Added' option")

        let lastReadOption = app.buttons["Last Read"]
        XCTAssertTrue(lastReadOption.exists, "Sort menu should show 'Last Read' option")
    }

    /// Runs iOS 17 accessibility audit on the populated state.
    func testPopulatedStateAccessibilityAudit() throws {
        let libraryView = app.otherElements[AccessibilityID.libraryView]
        XCTAssertTrue(libraryView.waitForExistence(timeout: 5))

        auditCurrentScreen(app: app)
    }
}
