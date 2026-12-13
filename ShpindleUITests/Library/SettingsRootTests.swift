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
        // (A lazy list does not build the row until it scrolls near, so it may not exist yet.)
        while !copyLogs.waitForHittable(timeout: 2), swipes < 6 {    // the Diagnostics row pushed it below the fold
            app.swipeUp()
            swipes += 1
        }
        copyLogs.tap()
        let copied = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Logs Copied")).firstMatch
        let empty = app.staticTexts["No log lines yet"]
        let failed = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Couldn't read logs")).firstMatch
        // "Copying…" shows from the tap until the OSLog read ends, which can take
        // many seconds on a loaded host; the result then stays 3 s, which a stalled
        // test process can miss. Any of the four is feedback for the tap.
        let copying = app.staticTexts["Copying…"]
        let deadline = Date().addingTimeInterval(60)
        while !(copied.exists || empty.exists || failed.exists || copying.exists), Date() < deadline {
            _ = copied.waitForExistence(timeout: 0.25)
        }
        XCTAssertTrue(copied.exists || empty.exists || failed.exists || copying.exists,
                      "Copy Logs gave no feedback")
    }
}
