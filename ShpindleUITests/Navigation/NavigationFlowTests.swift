import XCTest

/// WI-UI-15: Full navigation flow integration tests.
///
/// Verifies end-to-end navigation: library -> reader -> settings -> back,
/// reader -> annotations -> tab switch -> dismiss, and edge cases like
/// rapid navigation and reduce-motion transitions.
@MainActor
final class NavigationFlowTests: XCTestCase {

    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = launchApp(seed: .epubFixture)
    }

    override func tearDownWithError() throws {
        app = nil
    }

    // MARK: - Helpers

    /// Navigate to the first book in the library and wait for the reader to load.
    @discardableResult
    private func navigateToFirstBook() -> Bool {
        tapFirstBook(in: app)
        return showReaderHUD(in: app)
    }

    /// Navigate back to library from reader.
    private func navigateBackToLibrary() {
        let backButton = app.buttons[AccessibilityID.readerBackButton]
        if backButton.waitForExistence(timeout: 3) {
            backButton.tap()
        }
    }

    /// Reveals the auto-hidden reader chrome (a content tap toggles it
    /// on) and returns the bottom-chrome button for `id`.
    private func chromeButton(_ id: String) -> XCUIElement {
        let button = app.buttons[id]
        if !button.waitForExistence(timeout: 3) {
            app.tap()
        }
        return button
    }

    // MARK: - Library to Reader and Back

    /// Tap book -> verify reader appears -> tap back -> verify library returns.
    func testLibraryToReaderAndBack() throws {
        // Navigate to reader
        XCTAssertTrue(navigateToFirstBook(), "Should navigate to reader")

        // Verify reader chrome is present
        let settingsButton = app.buttons[AccessibilityID.readerSettingsButton]
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 3),
                      "Reader settings button should be visible")

        // Navigate back
        navigateBackToLibrary()

        // Verify library is visible again
        let libraryView = app.otherElements[AccessibilityID.libraryView]
        XCTAssertTrue(libraryView.waitForExistence(timeout: 5),
                      "Library view should reappear after navigating back")
    }

    // MARK: - Reader Settings Round Trip

    /// Reader -> tap settings -> verify sheet -> dismiss -> verify reader.
    func testReaderSettingsRoundTrip() throws {
        XCTAssertTrue(navigateToFirstBook(), "Should navigate to reader")

        // Open settings sheet
        let settingsButton = app.buttons[AccessibilityID.readerSettingsButton]
        XCTAssertTrue(settingsButton.waitForHittable(timeout: 3),
                      "Settings button should be hittable")
        settingsButton.tap()

        // Verify settings sheet appears
        let settingsPanel = app.otherElements[AccessibilityID.readerSettingsPanel]
        XCTAssertTrue(settingsPanel.waitForExistence(timeout: 5),
                      "Reader settings panel should appear")

        let settingsTitle = app.staticTexts["Display"]
        XCTAssertTrue(settingsTitle.waitForExistence(timeout: 3),
                      "Settings panel should show 'Display' title")

        // Dismiss by swiping down
        settingsPanel.swipeDown()

        // Verify reader is still visible after dismissal
        let backButton = app.buttons[AccessibilityID.readerBackButton]
        XCTAssertTrue(backButton.waitForExistence(timeout: 5),
                      "Reader should be visible after dismissing settings")
    }

    // MARK: - Reader Annotations Round Trip

    /// Reader -> tap annotations -> verify panel -> switch tab -> dismiss -> verify reader.
    func testReaderAnnotationsRoundTrip() throws {
        XCTAssertTrue(navigateToFirstBook(), "Should navigate to reader")

        // Feature #62: the Notes bottom-chrome button opens `HighlightsSheet`.
        let annotationsButton = chromeButton(AccessibilityID.readerAnnotationsButton)
        XCTAssertTrue(annotationsButton.waitForHittable(timeout: 10),
                      "Notes button should be hittable")
        annotationsButton.tap()

        // Verify HighlightsSheet appears
        let annotationsPanel = app.otherElements[AccessibilityID.highlightsSheet]
        XCTAssertTrue(annotationsPanel.waitForExistence(timeout: 5),
                      "HighlightsSheet should appear")

        // Switch to a different filter (e.g., Highlights)
        let highlightsFilter = app.buttons[AccessibilityID.highlightsSheetFilterHighlights]
        if highlightsFilter.waitForExistence(timeout: 3) {
            highlightsFilter.tap()
        }

        // Dismiss by swiping down
        annotationsPanel.swipeDown()

        // Verify reader is still visible
        let backButton = app.buttons[AccessibilityID.readerBackButton]
        XCTAssertTrue(backButton.waitForExistence(timeout: 5),
                      "Reader should be visible after dismissing annotations panel")
    }

    // MARK: - Full Navigation Round Trip

    /// Library -> book -> settings -> dismiss -> annotations -> dismiss -> back -> library.
    func testFullNavigationRoundTrip() throws {
        // Step 1: Library -> Reader
        XCTAssertTrue(navigateToFirstBook(), "Should navigate to reader")

        // Step 2: Reader -> Settings sheet
        let settingsButton = chromeButton(AccessibilityID.readerSettingsButton)
        XCTAssertTrue(settingsButton.waitForHittable(timeout: 10))
        settingsButton.tap()

        let settingsPanel = app.otherElements[AccessibilityID.readerSettingsPanel]
        XCTAssertTrue(settingsPanel.waitForExistence(timeout: 5),
                      "Settings panel should appear")

        // Step 3: Dismiss settings
        settingsPanel.swipeDown()

        // Step 4: Reader -> HighlightsSheet (the Notes bottom-chrome button)
        let annotationsButton = chromeButton(AccessibilityID.readerAnnotationsButton)
        XCTAssertTrue(annotationsButton.waitForHittable(timeout: 10),
                      "Notes button should be hittable after settings dismiss")
        annotationsButton.tap()

        let annotationsPanel = app.otherElements[AccessibilityID.highlightsSheet]
        XCTAssertTrue(annotationsPanel.waitForExistence(timeout: 5),
                      "HighlightsSheet should appear")

        // Step 5: Dismiss annotations
        annotationsPanel.swipeDown()

        // Step 6: Reader -> Library
        navigateBackToLibrary()

        // Step 7: Verify library
        let libraryView = app.otherElements[AccessibilityID.libraryView]
        XCTAssertTrue(libraryView.waitForExistence(timeout: 5),
                      "Library view should reappear after full round trip")
    }

    // MARK: - Back Navigation

    /// Open a book, show the HUD as soon as there is a page, and go straight back.
    func testBackAsSoonAsPageAppears() throws {
        tapFirstBook(in: app)
        XCTAssertTrue(showReaderHUD(in: app), "Reader should show its HUD on a tap")
        app.buttons[AccessibilityID.readerBackButton].tap()

        // The library stays in the accessibility tree behind the reader, so
        // check that a book card can be tapped again.
        let card = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")
        ).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 10),
                      "Library should be on screen again")
    }

    // MARK: - Reduce Motion Transitions

    /// With reduce motion enabled, navigation transitions complete without animation.
    func testReduceMotionTransitions() throws {
        // Relaunch with reduce motion flag
        app.terminate()
        app = launchApp(seed: .epubFixture, reduceMotion: true)

        // Full round trip with reduce motion
        XCTAssertTrue(navigateToFirstBook(), "Should navigate to reader with reduce motion")

        // Open and dismiss settings
        let settingsButton = app.buttons[AccessibilityID.readerSettingsButton]
        XCTAssertTrue(settingsButton.waitForHittable(timeout: 3))
        settingsButton.tap()

        let settingsPanel = app.otherElements[AccessibilityID.readerSettingsPanel]
        XCTAssertTrue(settingsPanel.waitForExistence(timeout: 5),
                      "Settings should appear with reduce motion")
        settingsPanel.swipeDown()

        // Navigate back
        navigateBackToLibrary()

        let libraryView = app.otherElements[AccessibilityID.libraryView]
        XCTAssertTrue(libraryView.waitForExistence(timeout: 5),
                      "Library should appear after reduce-motion round trip")
    }
}
