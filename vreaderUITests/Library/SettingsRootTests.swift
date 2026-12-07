import XCTest

@MainActor
final class SettingsRootTests: XCTestCase {
    func testSettingsRootAndCopyLogs() {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--seed-empty", "--reset-preferences"]
        app.launch()

        let settings = app.buttons["settingsToolbarButton"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()

        XCTAssertTrue(app.staticTexts["Account"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Reading"].exists)
        XCTAssertTrue(app.staticTexts["About"].exists)

        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Settings root"
        screenshot.lifetime = .keepAlways
        add(screenshot)

        app.buttons["settingsCopyLogs"].tap()
        XCTAssertTrue(app.staticTexts["Logs Copied"].waitForExistence(timeout: 5))
    }
}
