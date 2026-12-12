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

    /// Task 0120: a phone that never stored a layout (no
    /// `--reader-default-layout`) and has no reading speed yet. The setting is
    /// on: "Estimating pace…" shows at once, and a figure after two turns.
    func testEstimatingThenFigureAfterTwoTurnsWithNoStoredLayout() {
        app.terminate()
        // The multi-chapter fixture: the mini one has only two pages.
        app = launchApp(
            seed: .multiChapterEPUB, resetPreferences: true,
            extraLaunchArguments: ["-readerShowTimeLeft", "YES"])
        XCTAssertTrue(openSeededBook(), "Seeded EPUB should open")
        let estimating = app.descendants(matching: .any)["readerTimeLeftEstimating"]
        XCTAssertTrue(estimating.waitForExistence(timeout: 10), "Estimating pace… after open")
        XCTAssertEqual(estimating.label, "Estimating reading pace")
        attach("time-left-estimating")

        let figure = app.descendants(matching: .any)["readerTimeLeft"]
        let back = app.buttons[AccessibilityID.readerBackButton]
        for turn in 1...2 {
            // Full screen, so the tap lands on the page's right-hand zone.
            if back.isHittable {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                let hidden = XCTNSPredicateExpectation(
                    predicate: NSPredicate(format: "isHittable == false"), object: back)
                XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 5), .completed, "HUD hides")
            }
            readPage()
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5)).tap()
            XCTAssertTrue(showReaderHUD(in: app, timeout: 10))
            if turn == 1 {
                XCTAssertTrue(estimating.waitForExistence(timeout: 5), "One turn is not enough")
            }
        }
        XCTAssertTrue(figure.waitForExistence(timeout: 10), "A figure after two turns")
        XCTAssertTrue(figure.label.hasSuffix("left in book"), "got: \(figure.label)")
        XCTAssertFalse(estimating.exists)
        attach("time-left-after-two-turns")
    }

    /// Stays on the page long enough for a plausible reading speed.
    private func readPage() {
        let reading = XCTestExpectation(description: "reading the page")
        reading.isInverted = true
        wait(for: [reading], timeout: Self.secondsPerPage)
    }

    private static let secondsPerPage: TimeInterval = 6

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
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
