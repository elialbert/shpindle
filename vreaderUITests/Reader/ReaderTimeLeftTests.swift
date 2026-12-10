// Task 0108: "Show time left" is off by default (no label); turned on, the
// bottom chrome shows the readout once the estimator has a speed.

import XCTest

@MainActor
final class ReaderTimeLeftTests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = launchApp(
            seed: .epubFixture,
            resetPreferences: true,
            extraLaunchArguments: ["--seed-reading-speed", "--reader-default-layout=paged"]
        )
    }

    override func tearDownWithError() throws { app = nil }

    private func openSeededBook() -> Bool {
        let card = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")
        ).firstMatch
        let row = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'bookRow_'")
        ).firstMatch
        for _ in 0..<3 {
            if card.waitForExistence(timeout: 15) {
                if card.waitForHittable(timeout: 8) || card.exists { card.tap() }
            } else if row.waitForExistence(timeout: 3) {
                if row.waitForHittable(timeout: 8) || row.exists { row.tap() }
            }
            if showReaderHUD(in: app, timeout: 20) { return true }
        }
        return false
    }

    func testTimeLeftOffByDefaultThenAppearsWhenEnabled() {
        XCTAssertTrue(openSeededBook(), "Seeded EPUB should open")
        let label = app.descendants(matching: .any)["readerTimeLeft"]

        // Off by default: nothing is shown after a page turn.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5)).tap()
        XCTAssertFalse(label.waitForExistence(timeout: 3), "Time left must be hidden by default")

        // Turn it on in the display panel.
        if !app.buttons[AccessibilityID.readerSettingsButton].waitForExistence(timeout: 2) { app.tap() }
        let display = app.buttons[AccessibilityID.readerSettingsButton]
        XCTAssertTrue(display.waitForHittable(timeout: 10))
        display.tap()
        let toggle = app.switches["showTimeLeftToggle"]
        for _ in 0..<4 where !toggle.exists { app.swipeUp() }
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "Show time left toggle")
        XCTAssertEqual(toggle.value as? String, "0", "Toggle starts off")
        toggle.tap()
        XCTAssertEqual(toggle.value as? String, "1")
        app.swipeDown() // dismiss sheet

        // Turn pages until the readout appears.
        var seen = false
        for _ in 0..<6 where !seen {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5)).tap()
            if !app.buttons[AccessibilityID.readerBackButton].exists { app.tap() }
            seen = label.waitForExistence(timeout: 5)
        }
        XCTAssertTrue(seen, "Time left label should appear once enabled")
        XCTAssertTrue(label.label.contains("left"), "got: \(label.label)")
    }

    /// Opens the book with the setting forced on and attaches a screenshot of
    /// the bottom bar (kept for the phone-check evidence).
    private func shoot(theme: String) throws {
        app.terminate()
        app = launchApp(
            seed: .epubFixture,
            resetPreferences: true,
            extraLaunchArguments: [
                "--seed-reading-speed", "--reader-default-layout=paged",
                "-readerTheme", theme, "-readerShowTimeLeft", "YES",
            ]
        )
        XCTAssertTrue(openSeededBook())
        let label = app.descendants(matching: .any)["readerTimeLeft"]
        for _ in 0..<6 where !label.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5)).tap()
            if !app.buttons[AccessibilityID.readerBackButton].exists { app.tap() }
            _ = label.waitForExistence(timeout: 5)
        }
        XCTAssertTrue(label.exists, "label with setting forced on")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "time-left-\(theme)"
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testTimeLeftScreenshotPaper() throws { try shoot(theme: "paper") }
    func testTimeLeftScreenshotDark() throws { try shoot(theme: "dark") }
}
