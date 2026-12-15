// Purpose: Task 0218 — a runtime check in the simulator against the Shpindex dev
// server: sign in as e2e-a, leave the app and come back (the foreground retry path,
// `appBecameActive`), with the network monitor running. Afterwards Settings shows no
// "changes waiting to sync" line and the account screen still syncs. The host side
// reads the app's log for the foreground sync (see .task-report.md).
//
// Opt-in like 0180: runs only when the runner gets TEST_RUNNER_SHPINDEX_URL,
// TEST_RUNNER_E2E_A_USER and TEST_RUNNER_E2E_A_PASSWORD. Never put credentials in the repo.

import XCTest

@MainActor
final class Task0218OfflineSyncDevTests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment

    func testForegroundSyncLeavesNothingWaiting() throws {
        guard let server = env["SHPINDEX_URL"], let user = env["E2E_A_USER"],
              let password = env["E2E_A_PASSWORD"], !server.isEmpty, !user.isEmpty, !password.isEmpty else {
            throw XCTSkip("needs the shpindex dev credentials")
        }
        continueAfterFailure = false
        let app = launchApp(seed: .empty)
        openAccount(app)
        if !app.buttons["Sync Now"].waitForExistence(timeout: 3) {
            let serverField = app.textFields["Server URL (https://)"]
            XCTAssertTrue(serverField.waitForExistence(timeout: 5))
            serverField.tap(); serverField.typeText(server)
            app.textFields["Username"].tap(); app.textFields["Username"].typeText(user)
            app.secureTextFields["Password"].tap(); app.secureTextFields["Password"].typeText(password)
            app.buttons["Sign In"].tap()
            let reset = app.buttons["Reset Sync"]
            if reset.waitForExistence(timeout: 5) { reset.tap() }
        }
        XCTAssertTrue(app.buttons["Sync Now"].waitForExistence(timeout: 20), "signed in")
        let firstSync = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.staticTexts["Never"])
        wait(for: [firstSync], timeout: 30)    // "Last sync: Never" turns into a time

        // Leave and come back: the foreground path syncs (and would retry mid-backoff).
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 3)
        app.activate()
        XCTAssertTrue(app.buttons["Sync Now"].waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 5)

        // Nothing waits after a good sync: neither screen shows the status line.
        XCTAssertFalse(app.descendants(matching: .any)["shpindexSyncPendingStatus"].exists)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["settingsShpindexAccount"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["settingsSyncPendingStatus"].exists)
    }

    private func openAccount(_ app: XCUIApplication) {
        let settings = app.buttons[AccessibilityID.settingsToolbarButton]
        XCTAssertTrue(settings.waitForHittable(timeout: 10))
        settings.tap()
        let account = app.descendants(matching: .any)["settingsShpindexAccount"].firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 5))
        account.tap()
    }
}
