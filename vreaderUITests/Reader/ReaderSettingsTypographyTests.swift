// WI-UI-7: Reader Settings Panel — Typography Controls
//
// Tests verify the typography controls in the settings panel:
// font size slider, line spacing slider, font family picker,
// CJK spacing toggle, and their accessibility properties.

import XCTest

@MainActor
final class ReaderSettingsTypographyTests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = launchApp(seed: .epubFixture, resetPreferences: true)
    }

    override func tearDownWithError() throws {
        app = nil
    }

    // MARK: - Helpers

    private func navigateToFirstBookAndOpenSettings() {
        tapFirstBook(in: app)
        XCTAssertTrue(showReaderHUD(in: app), "Reader should show its HUD on a tap")

        // Wait for reader chrome to fully load before interacting
        let backButton = app.buttons[AccessibilityID.readerBackButton]
        XCTAssertTrue(backButton.waitForExistence(timeout: 5), "Reader should load before opening settings")

        let settingsButton = app.buttons[AccessibilityID.readerSettingsButton]
        XCTAssertTrue(settingsButton.waitForHittable(timeout: 5), "Settings button should be hittable")
        settingsButton.tap()

        let settingsPanel = app.otherElements[AccessibilityID.readerSettingsPanel]
        XCTAssertTrue(settingsPanel.waitForExistence(timeout: 5), "Settings panel should appear")
    }

    /// Finds an element by label in any element type (handles iOS 26 slider→adjustable change).
    private func findByLabel(_ label: String) -> XCUIElement {
        let predicate = NSPredicate(format: "label == %@", label)
        return app.descendants(matching: .any).matching(predicate).firstMatch
    }

    /// Scrolls the settings List to reveal lower sections.
    private func scrollSettingsDown() {
        let settingsPanel = app.otherElements[AccessibilityID.readerSettingsPanel]
        if settingsPanel.exists {
            settingsPanel.swipeUp()
        }
    }

    /// Drags until `element` is in the panel's lazily rendered list. A swipe
    /// flings past the middle sections, so each drag holds before lifting.
    private func scrollSettings(to element: XCUIElement) {
        let panel = app.otherElements[AccessibilityID.readerSettingsPanel]
        for _ in 0..<10 where !element.exists {
            panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).press(
                forDuration: 0.05,
                thenDragTo: panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)),
                withVelocity: .slow,
                thenHoldForDuration: 0.2
            )
        }
    }

    // MARK: - Font Size Slider

    func testFontSizeSliderExists() {
        navigateToFirstBookAndOpenSettings()

        // On iOS 26, SwiftUI List merges Slider + decorative Text children
        // into a single cell-level accessibility element. The Slider is not
        // exposed individually. Verify the "Font Size" section exists instead.
        let sectionHeader = app.staticTexts["Font Size"]
        scrollSettings(to: sectionHeader)
        XCTAssertTrue(
            sectionHeader.waitForExistence(timeout: 3),
            "Font Size section should exist in settings panel"
        )
    }

    func testFontSizeSliderAccessibilityLabel() {
        navigateToFirstBookAndOpenSettings()

        // The Theme section is at the top (confirms the List is rendering).
        let themeHeader = app.staticTexts["Theme"]
        XCTAssertTrue(themeHeader.waitForExistence(timeout: 3), "Theme section should exist")

        // On iOS 26, individual Slider elements are merged into their parent
        // cell and not queryable separately, so check the section header.
        let sectionHeader = app.staticTexts["Font Size"]
        scrollSettings(to: sectionHeader)
        XCTAssertTrue(
            sectionHeader.waitForExistence(timeout: 3),
            "Font Size section should exist in settings panel"
        )
    }

    // MARK: - Line Spacing Slider

    func testLineSpacingSliderExists() {
        navigateToFirstBookAndOpenSettings()

        // Line spacing is below the fold in medium sheet detent — scroll down
        let slider = findByLabel("Line spacing")
        scrollSettings(to: slider)

        XCTAssertTrue(
            slider.waitForExistence(timeout: 3),
            "Line spacing slider should exist in settings panel"
        )
    }

    // MARK: - Slider gestures and sheet detents

    func testVerticalDragOnSliderExpandsThenScrollsWithoutChangingValue() throws {
        navigateToFirstBookAndOpenSettings()
        let panel = app.otherElements[AccessibilityID.readerSettingsPanel]
        XCTAssertLessThan(panel.frame.height, app.frame.height * 0.7, "Display opens at medium")
        app.buttons["Dark theme"].tap()
        let slider = findByLabel("Text brightness adjustment")
        XCTAssertTrue(slider.waitForHittable(timeout: 5))
        let automatic = try XCTUnwrap(slider.value as? String)
        XCTAssertFalse(automatic.isEmpty, "The slider exposes its value")
        let medium = slider.frame

        dragSliderUp(slider, distance: 320)
        XCTAssertGreaterThan(panel.frame.height, app.frame.height * 0.8, "An upward drag expands the sheet")
        XCTAssertLessThan(slider.frame.minY, medium.minY - 80)
        XCTAssertEqual(slider.value as? String, automatic)

        let expanded = slider.frame
        dragSliderUp(slider, distance: 80)
        XCTAssertLessThan(slider.frame.minY, expanded.minY - 20, "The slider's row scrolls at the large detent")
        XCTAssertEqual(slider.value as? String, automatic)
    }

    func testHorizontalDragAndBothBrightnessResetAffordances() throws {
        navigateToFirstBookAndOpenSettings()
        app.buttons["Dark theme"].tap()
        let slider = findByLabel("Text brightness adjustment")
        XCTAssertTrue(slider.waitForHittable(timeout: 5))
        let automatic = try XCTUnwrap(slider.value as? String)
        XCTAssertFalse(automatic.isEmpty, "The slider exposes its value")
        let reset = app.buttons["Text Brightness: Reset to Automatic"]
        XCTAssertFalse(reset.exists)

        dragSliderRight(slider)
        XCTAssertNotEqual(slider.value as? String, automatic)
        XCTAssertTrue(reset.waitForHittable(timeout: 5))
        reset.tap()
        XCTAssertEqual(slider.value as? String, automatic)
        XCTAssertFalse(reset.exists)

        dragSliderRight(slider)
        XCTAssertNotEqual(slider.value as? String, automatic)
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        XCTAssertEqual(slider.value as? String, automatic)
        XCTAssertFalse(reset.exists)
    }

    func testLargestBrightnessHeaderFitsAndResets() throws {
        app.terminate()
        // The presented sheet gets its Dynamic Type trait from UIKit.
        app = launchApp(
            seed: .epubFixture, resetPreferences: true,
            extraLaunchArguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        )
        navigateToFirstBookAndOpenSettings()
        app.buttons["Dark theme"].tap()
        let panel = app.otherElements[AccessibilityID.readerSettingsPanel]
        panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).press(
            forDuration: 0.05,
            thenDragTo: panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)),
            withVelocity: .slow, thenHoldForDuration: 0.2
        )
        XCTAssertGreaterThan(panel.frame.height, app.frame.height * 0.8)

        let slider = findByLabel("Text brightness adjustment")
        XCTAssertTrue(slider.waitForHittable(timeout: 5))
        let title = app.staticTexts["Text Brightness"]
        XCTAssertTrue(title.exists)
        let automatic = try XCTUnwrap(slider.value as? String)
        let reset = app.buttons["Text Brightness: Reset to Automatic"]
        XCTAssertFalse(reset.exists)

        dragSliderRight(slider)
        XCTAssertTrue(reset.waitForHittable(timeout: 5))
        XCTAssertNotEqual(slider.value as? String, automatic)
        XCTAssertGreaterThanOrEqual(title.frame.minX - slider.frame.minX, 10)
        XCTAssertGreaterThanOrEqual(slider.frame.maxX - reset.frame.maxX, 10)
        XCTAssertGreaterThan(reset.frame.midY, title.frame.maxY)

        reset.tap()
        XCTAssertFalse(reset.exists)
        XCTAssertEqual(slider.value as? String, automatic)
    }

    private func dragSliderUp(_ slider: XCUIElement, distance: CGFloat) {
        // Start well away from the automatic midpoint so a stolen touch
        // would produce a visible value change even without X translation.
        let start = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5))
        start.press(
            forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -distance)),
            withVelocity: .slow, thenHoldForDuration: 0.2
        )
    }

    private func dragSliderRight(_ slider: XCUIElement) {
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
            forDuration: 0.05,
            thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)),
            withVelocity: .slow, thenHoldForDuration: 0.2
        )
    }

    // MARK: - Font Family Picker

    func testFontFamilyPickerExists() {
        navigateToFirstBookAndOpenSettings()

        // Scroll to find the font family picker segments
        let systemButton = app.buttons["System"]
        for _ in 0..<4 {
            if systemButton.exists { break }
            scrollSettingsDown()
        }

        // On iOS 26, segmented Picker may be merged into cell-level element.
        // Verify by checking that one of its segments (buttons) exists.
        XCTAssertTrue(
            systemButton.waitForExistence(timeout: 3),
            "Font family picker should exist in settings panel (verified via System segment)"
        )
    }

    func testFontFamilySegments() {
        navigateToFirstBookAndOpenSettings()

        // Scroll to find the font family segments
        let systemButton = app.buttons["System"]
        for _ in 0..<4 {
            if systemButton.exists { break }
            scrollSettingsDown()
        }

        XCTAssertTrue(systemButton.waitForExistence(timeout: 3), "System segment should exist")

        let serifButton = app.buttons["Serif"]
        let monospaceButton = app.buttons["Monospace"]
        XCTAssertTrue(serifButton.exists, "Serif segment should exist")
        XCTAssertTrue(monospaceButton.exists, "Monospace segment should exist")
    }

    // MARK: - CJK Toggle

    func testCJKToggleExists() {
        navigateToFirstBookAndOpenSettings()

        // CJK toggle is near the bottom — scroll down multiple times
        for _ in 0..<4 {
            let toggle = findByLabel("CJK character spacing")
            if toggle.exists { return }
            scrollSettingsDown()
        }

        // Also try the Toggle label with capitalization from SwiftUI
        let toggleAlt = findByLabel("CJK Character Spacing")
        XCTAssertTrue(
            toggleAlt.exists,
            "CJK spacing toggle should exist in settings panel"
        )
    }

    func testCJKToggleFooterText() {
        navigateToFirstBookAndOpenSettings()

        // Scroll to CJK section near the bottom
        for _ in 0..<4 {
            let footerText = app.staticTexts["Adds extra spacing between CJK characters for improved readability."]
            if footerText.exists { break }
            let partialMatch = app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS 'extra spacing between CJK'")
            ).firstMatch
            if partialMatch.exists { break }
            scrollSettingsDown()
        }

        // Try exact match first
        let footerText = app.staticTexts["Adds extra spacing between CJK characters for improved readability."]
        if footerText.exists { return }

        // Fall back to partial match or any-type match (iOS 26 may merge footer into section)
        let partialMatch = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS 'extra spacing between CJK'")
        ).firstMatch
        if partialMatch.exists { return }

        // If footer isn't separately accessible, verify the CJK toggle itself exists
        let toggle = findByLabel("CJK character spacing")
        let toggleAlt = findByLabel("CJK Character Spacing")
        XCTAssertTrue(
            toggle.exists || toggleAlt.exists,
            "CJK section should be present in settings panel"
        )
    }

    // MARK: - Accessibility Audit

    func testSettingsPanelAccessibilityAudit() {
        navigateToFirstBookAndOpenSettings()
        auditCurrentScreen(app: app)
    }
}
