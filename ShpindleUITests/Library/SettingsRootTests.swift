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

        // A fresh launch may have no OSLog lines yet (the row then says "No log
        // lines yet" instead of "Logs Copied"). Which one depends on the sim, so
        // the test checks that the row gives feedback; LogCopyFeedbackTests
        // covers the copied/empty split.
        let copyLogs = app.buttons["settingsCopyLogs"]
        var swipes = 0
        while !copyLogs.isHittable, swipes < 6 {    // the Diagnostics row pushed it below the fold
            app.swipeUp()
            swipes += 1
        }
        copyLogs.tap()
        let copied = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Logs Copied")).firstMatch
        let empty = app.staticTexts["No log lines yet"]
        let failed = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Couldn't read logs")).firstMatch
        let deadline = Date().addingTimeInterval(5)
        while !(copied.exists || empty.exists || failed.exists), Date() < deadline {
            _ = copied.waitForExistence(timeout: 0.25)
        }
        XCTAssertTrue(copied.exists || empty.exists || failed.exists, "Copy Logs gave no feedback")
    }
}
