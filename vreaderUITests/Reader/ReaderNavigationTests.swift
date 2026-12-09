// WI-UI-6: Reader Container View — Navigation and Chrome
//
// Tests verify reader navigation from library, toolbar button presence,
// accessibility labels, and basic back-navigation.

import XCTest

@MainActor
final class ReaderNavigationTests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = launchApp(seed: .epubFixture)
    }

    override func tearDownWithError() throws {
        app = nil
    }

    private func openReader() {
        tapFirstBook(in: app)
        XCTAssertTrue(showReaderHUD(in: app), "Reader should show its HUD on a tap")
    }

    // MARK: - Navigation to Format Readers

    func testNavigateToEPUBReader() {
        app = launchApp(seed: .books)
        tapBook(titled: "Test EPUB Book", in: app)
        let placeholder = app.staticTexts[AccessibilityID.epubReaderPlaceholder]
        XCTAssertTrue(
            placeholder.waitForExistence(timeout: 5),
            "EPUB reader placeholder should appear after tapping an EPUB book"
        )
    }

    func testNavigateToPDFReader() {
        app = launchApp(seed: .books)
        tapBook(titled: "Test PDF Document", in: app)
        let container = app.otherElements[AccessibilityID.pdfReaderContainer]
        XCTAssertTrue(
            container.waitForExistence(timeout: 5),
            "PDF reader container should appear after tapping a PDF book"
        )
    }

    // MARK: - Back Navigation

    func testBackButtonReturnsToLibrary() {
        openReader()

        let backButton = app.buttons[AccessibilityID.readerBackButton]
        XCTAssertTrue(
            backButton.waitForExistence(timeout: 5),
            "Back button should exist in reader toolbar"
        )
        backButton.tap()

        let libraryView = app.otherElements[AccessibilityID.libraryView]
        XCTAssertTrue(
            libraryView.waitForExistence(timeout: 5),
            "Library view should reappear after tapping back"
        )
    }

    // MARK: - Toolbar Buttons

    func testToolbarButtonsExist() {
        openReader()

        let searchButton = app.buttons[AccessibilityID.readerSearchButton]
        let annotationsButton = app.buttons[AccessibilityID.readerAnnotationsButton]
        let settingsButton = app.buttons[AccessibilityID.readerSettingsButton]

        XCTAssertTrue(searchButton.waitForExistence(timeout: 5), "Search button should exist")
        XCTAssertTrue(annotationsButton.waitForExistence(timeout: 5), "Annotations button should exist")
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 5), "Settings button should exist")
    }

    func testToolbarButtonAccessibilityLabels() {
        openReader()

        let searchButton = app.buttons["Search in book"]
        let annotationsButton = app.buttons["Bookmarks and annotations"]
        let settingsButton = app.buttons["Reading settings"]

        XCTAssertTrue(
            searchButton.waitForExistence(timeout: 5),
            "Search button should have label 'Search in book'"
        )
        XCTAssertTrue(
            annotationsButton.waitForExistence(timeout: 5),
            "Annotations button should have label 'Bookmarks and annotations'"
        )
        XCTAssertTrue(
            settingsButton.waitForExistence(timeout: 5),
            "Settings button should have label 'Reading settings'"
        )
    }

    func testAllToolbarButtonsHittable() {
        openReader()

        let searchButton = app.buttons[AccessibilityID.readerSearchButton]
        let annotationsButton = app.buttons[AccessibilityID.readerAnnotationsButton]
        let settingsButton = app.buttons[AccessibilityID.readerSettingsButton]

        XCTAssertTrue(searchButton.waitForHittable(timeout: 5), "Search button should be hittable")
        XCTAssertTrue(annotationsButton.waitForHittable(timeout: 5), "Annotations button should be hittable")
        XCTAssertTrue(settingsButton.waitForHittable(timeout: 5), "Settings button should be hittable")
    }

    // MARK: - Accessibility

    func testReaderChromeAccessibilityAudit() {
        openReader()

        // Wait for reader to fully load
        let backButton = app.buttons[AccessibilityID.readerBackButton]
        XCTAssertTrue(backButton.waitForExistence(timeout: 5))

        // `.hitRegion` is ignored only for these ids (same idea as the 0068
        // `.elementDetection` exclusion and TOCSheet's `.hitRegion` exclusion in
        // GlobalAccessibilityAuditTests, but scoped to elements):
        //  - readerTitleLabel, readerProgressLabel: static text that cannot be
        //    acted on, so a 44 pt hit area is a false positive.
        //  - readerMetricsReadout: compact designed readout directly under the
        //    scrubber; growing it upward would cover the scrubber. Its tap shape
        //    is widened sideways/downward; VoiceOver activation is unaffected.
        auditCurrentScreen(
            app: app,
            ignoringHitRegionFor: ["readerTitleLabel", "readerProgressLabel", "readerMetricsReadout"]
        )
    }
}
