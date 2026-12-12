// Purpose: Tests for library empty state layout and element presence.
// Verifies the empty state container, import button, navigation title,
// and accessibility audit compliance when no books are seeded.
//
// @coordinates-with: LaunchHelper.swift, TestConstants.swift, LibraryView.swift

import XCTest

@MainActor
final class LibraryEmptyStateTests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = launchApp(seed: .empty)
    }

    override func tearDownWithError() throws {
        app = nil
    }

    // MARK: - Element Presence

    /// Verifies all empty state elements are present: icon, title, description, and import button.
    func testEmptyStateShowsAllElements() {
        let emptyState = app.otherElements[AccessibilityID.emptyLibraryState]
        XCTAssertTrue(
            emptyState.waitForExistence(timeout: 5),
            "Empty state container should exist when library is empty"
        )

        // Title text
        let title = app.staticTexts["Your Library is Empty"]
        XCTAssertTrue(title.waitForExistence(timeout: 5), "Empty state title should be visible")

        // Description text
        let description = app.staticTexts["Import books to start reading. Supports EPUB, PDF, and Kindle formats."]
        XCTAssertTrue(description.exists, "Empty state description should be visible")

        // Import button
        let importButton = app.buttons[AccessibilityID.importBooksButton]
        XCTAssertTrue(importButton.exists, "Import Books button should be visible")
    }

    /// Verifies the Import Books button is hittable (visible, enabled, tappable).
    func testImportButtonIsHittable() {
        let importButton = app.buttons[AccessibilityID.importBooksButton]
        XCTAssertTrue(
            importButton.waitForHittable(timeout: 5),
            "Import Books button should be hittable"
        )
    }

    /// Verifies the title is "Library". Since the feature #60 re-skin the
    /// system navigation bar is hidden and the title is a static text.
    func testNavigationTitleIsLibrary() {
        let title = app.staticTexts["Library"]
        XCTAssertTrue(
            title.waitForExistence(timeout: 5),
            "Library title should be shown"
        )
    }

    /// Verifies the Shpindex library nav button is shown in the empty signed-out
    /// state (while Search is omitted) and opens the sign-in flow.
    func testEmptyStateNavBarShowsShpindexAndOpensSignIn() {
        let shpindex = app.buttons[AccessibilityID.shpindexLibraryButton]
        XCTAssertTrue(shpindex.waitForHittable(timeout: 5))
        XCTAssertEqual(shpindex.label, "Shpindex library")
        XCTAssertFalse(
            app.buttons[AccessibilityID.librarySearchToggleButton].exists,
            "Search button should be omitted in an empty library"
        )
        XCTAssertTrue(app.buttons[AccessibilityID.libraryMoreMenuButton].waitForHittable(timeout: 5))

        shpindex.tap()
        let navTitle = app.navigationBars["Shpindex Account"]
        XCTAssertTrue(
            navTitle.waitForExistence(timeout: 5),
            "Tapping Shpindex library while signed out should open Shpindex Account sign-in"
        )
    }

    /// Runs iOS 17 accessibility audit on the empty state.
    func testEmptyStateAccessibilityAudit() {
        let emptyState = app.otherElements[AccessibilityID.emptyLibraryState]
        XCTAssertTrue(emptyState.waitForExistence(timeout: 5))

        auditCurrentScreen(app: app)
    }
}
