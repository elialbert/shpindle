import XCTest

/// Task 0110: Settings → Display edits the shared theme; the next book opens in it.
@MainActor
final class SettingsDisplayTests: XCTestCase {
    func testThemeChangedInSettingsAppliesToOpenedBook() {
        let app = launchApp(seed: .epubFixture, resetPreferences: true)

        let settings = app.buttons["settingsToolbarButton"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()

        let row = app.buttons["settingsDisplay"]
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Display row should be in Settings")
        attach(app, "Settings with Display row")
        row.tap()

        let sepia = app.buttons["Sepia theme"]
        XCTAssertTrue(sepia.waitForExistence(timeout: 5))
        sepia.tap()
        XCTAssertTrue(sepia.isSelected)
        attach(app, "Display screen")

        app.buttons["Done"].firstMatch.tap()

        tapFirstBook(in: app)
        XCTAssertTrue(showReaderHUD(in: app), "Reader should open")
        attach(app, "Book opened after change")

        let panelButton = app.buttons[AccessibilityID.readerSettingsButton]
        XCTAssertTrue(panelButton.waitForHittable(timeout: 5))
        panelButton.tap()
        let reader = app.buttons["Sepia theme"]
        XCTAssertTrue(reader.waitForExistence(timeout: 5))
        XCTAssertTrue(reader.isSelected, "Reader should have picked up the theme set in Settings")
    }

    func testDisplayScreenInLightAndDark() {
        let app = launchApp(seed: .epubFixture, resetPreferences: true)
        app.buttons["settingsToolbarButton"].tap()
        XCTAssertTrue(app.buttons["settingsDisplay"].waitForExistence(timeout: 10))
        app.buttons["settingsDisplay"].tap()
        for name in ["Paper", "Dark"] {
            let swatch = app.buttons["\(name) theme"]
            XCTAssertTrue(swatch.waitForExistence(timeout: 5))
            swatch.tap()
            XCTAssertTrue(swatch.isSelected)
            attach(app, "Display screen \(name)")
        }
        app.buttons["Done"].firstMatch.tap()
        tapFirstBook(in: app)
        XCTAssertTrue(showReaderHUD(in: app))
        attach(app, "Book opened in Dark")
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
