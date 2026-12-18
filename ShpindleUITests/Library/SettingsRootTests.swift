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
        // About sits near the bottom of a lazy list; the Updates toggles (task
        // 0236 added Teammates) can push it below the fold, so scroll to it.
        let about = app.staticTexts["About"]
        var aboutSwipes = 0
        while !about.waitForExistence(timeout: 2), aboutSwipes < 6 {
            app.swipeUp()
            aboutSwipes += 1
        }
        XCTAssertTrue(about.exists)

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
        // One query for the three results, awaited once: the row says "Copying…"
        // from the tap until the OSLog read ends (many seconds on a loaded host),
        // then shows the result for 3 s. A single wait cannot miss it between
        // reads, and "Copying…" alone is not feedback.
        let result = app.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH %@ OR label == %@ OR label BEGINSWITH %@",
            "Logs Copied", "No log lines yet", "Couldn't read logs"
        )).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 60), "Copy Logs gave no feedback")
    }
}
