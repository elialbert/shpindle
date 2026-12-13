// Purpose: Task 0190 — the "Report a problem" sheet from Settings → About sends a report
// through the diagnostics sender, against the in-process fixture server (`--shpindex-fixture`),
// and shows "Sent".
//
// @coordinates-with: ReportProblemSheet.swift, SettingsView.swift, ShpindexFixtureServer.swift

import XCTest

@MainActor
final class ReportProblemUITests: XCTestCase {
    func testSettingsReportProblemSendsAndShowsSent() {
        continueAfterFailure = false
        let app = launchApp(seed: .empty, extraLaunchArguments: ["--shpindex-fixture"])

        let settings = app.buttons["settingsToolbarButton"]
        XCTAssertTrue(settings.waitForHittable(timeout: 10), "Settings button should be hittable")
        settings.tap()

        let row = app.buttons["settingsReportProblem"]
        var tries = 0
        while !row.isHittable && tries < 6 {
            app.swipeUp()
            tries += 1
        }
        XCTAssertTrue(row.waitForHittable(timeout: 5), "Report a problem row should be reachable in About")
        row.tap()

        XCTAssertTrue(app.otherElements["reportProblemSheet"].waitForExistence(timeout: 5)
                      || app.navigationBars.firstMatch.waitForExistence(timeout: 5))
        let send = app.buttons["reportProblemSend"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertFalse(send.isEnabled, "Send needs a note")

        let note = app.textViews["reportProblemNote"]
        XCTAssertTrue(note.waitForHittable(timeout: 5))
        note.tap()
        note.typeText("UI test: the page jumps")
        XCTAssertTrue(send.isEnabled)
        send.tap()

        let result = app.staticTexts["reportProblemResult"]
        XCTAssertTrue(result.waitForExistence(timeout: 15), "A result should show after sending")
        XCTAssertEqual(result.label, "Sent")
        XCTAssertTrue(app.buttons["reportProblemDone"].exists)
    }

    /// The reader's More menu has a "Report a problem" row that opens the same sheet, and the
    /// fixture account is allowed, so the report is sent.
    func testReaderMoreMenuReportProblemSends() {
        continueAfterFailure = false
        let app = launchApp(seed: .epubFixture, extraLaunchArguments: ["--shpindex-fixture"])
        tapFirstBook(in: app)
        XCTAssertTrue(showReaderHUD(in: app), "Reader should show its HUD on a tap")

        let more = app.buttons["readerMoreButton"]
        XCTAssertTrue(more.waitForHittable(timeout: 15), "More button")
        more.tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] 'Report a problem'")).firstMatch
        XCTAssertTrue(row.waitForHittable(timeout: 12), "Report a problem row")
        row.tap()

        let note = app.textViews["reportProblemNote"]
        XCTAssertTrue(note.waitForHittable(timeout: 8))
        note.tap()
        note.typeText("UI test from the reader")
        app.buttons["reportProblemSend"].tap()

        let result = app.staticTexts["reportProblemResult"]
        XCTAssertTrue(result.waitForExistence(timeout: 15))
        XCTAssertEqual(result.label, "Sent")
    }
}
