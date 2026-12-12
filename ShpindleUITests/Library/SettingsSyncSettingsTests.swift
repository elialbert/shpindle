import XCTest

/// Task 0111: Settings shows "Sync settings", on by default, once signed in to Shpindex.
@MainActor
final class SettingsSyncSettingsTests: XCTestCase {
    func testSyncSettingsToggleIsOnByDefaultWhenSignedIn() {
        let app = launchApp(seed: .empty, resetPreferences: true, extraLaunchArguments: ["--shpindex-fixture"])
        let settings = app.buttons["settingsToolbarButton"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()

        let toggle = app.switches["settingsSyncSettingsToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "Sync settings toggle should show when signed in")
        XCTAssertEqual(toggle.value as? String, "1", "Sync settings should be on by default")
        attach(app, "Settings - Sync settings on")

        toggle.tap()
        XCTAssertEqual(toggle.value as? String, "0")
        toggle.tap()
        XCTAssertEqual(toggle.value as? String, "1")
    }

    func testSyncSettingsToggleIsHiddenWhenSignedOut() {
        let app = launchApp(seed: .empty, resetPreferences: true)
        app.buttons["settingsToolbarButton"].tap()
        XCTAssertTrue(app.buttons["settingsDisplay"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.switches["settingsSyncSettingsToggle"].exists)
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
