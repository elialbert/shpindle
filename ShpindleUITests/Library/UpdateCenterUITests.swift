// Purpose: Task 0219 simulator check. Seeds the inbox (`--seed-update-center`) and drives the
// bell, badge, list, Mark all read, a missing-book tap and the four Settings toggles.
//
// @coordinates-with: TestSeeder+UpdateCenter.swift, UpdateCenterView.swift, SettingsView.swift

import XCTest

@MainActor
final class UpdateCenterUITests: XCTestCase {
    private func launch(dark: Bool) -> XCUIApplication {
        launchApp(
            seed: .books, colorScheme: dark ? .dark : .light, resetPreferences: true,
            extraLaunchArguments: ["--shpindex-fixture", "--seed-update-center", "-readerTheme", dark ? "dark" : "paper"]
        )
    }

    func testInboxListBadgeAndMarkAllRead() {
        let app = launch(dark: false)
        let bell = app.buttons["updatesBellButton"]
        XCTAssertTrue(bell.waitForExistence(timeout: 10))
        XCTAssertTrue(bell.label.contains("unread"), "bell label: \(bell.label)")
        XCTAssertTrue(app.otherElements["updatesBadge"].exists || app.staticTexts["updatesBadge"].exists)
        attach("1-badge-light")

        bell.tap()
        XCTAssertTrue(app.otherElements["updatesView"].waitForExistence(timeout: 5)
            || app.navigationBars.firstMatch.waitForExistence(timeout: 5))
        let rows = app.descendants(matching: .any).matching(identifier: "updateRow")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(rows.count, 5)
        attach("2-inbox-light")

        let markAll = app.buttons["updatesMarkAllReadButton"]
        XCTAssertTrue(markAll.isEnabled)
        markAll.tap()
        XCTAssertFalse(markAll.isEnabled, "Mark all read should disable once nothing is unread")
        attach("4-inbox-all-read")
        app.buttons["updatesDoneButton"].tap()
        XCTAssertEqual(app.buttons["updatesBellButton"].label, "Updates")
    }

    /// Task 0236: the seeded teammate row is listed and opens its book.
    func testTeammateRowHidesAheadNotesUntilShown() {
        let app = launch(dark: false)
        app.buttons["updatesBellButton"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Sara · 3 notes'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        func text(_ part: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
        }
        XCTAssertTrue(text("A passage you have read").waitForExistence(timeout: 10), "read notes show their text")
        XCTAssertTrue(app.descendants(matching: .any)["annotationsYouAreHere"].exists)
        let toggle = app.buttons["annotationsAheadToggle"]
        XCTAssertTrue(toggle.exists)
        XCTAssertFalse(text("The butler did it").exists, "an ahead note's text is not built while hidden")
        attach("7-team-row-hidden")
        toggle.tap()
        XCTAssertTrue(text("The butler did it").waitForExistence(timeout: 5))
        attach("8-team-row-shown")
        // Closing and opening the row hides the ahead note again.
        row.tap()
        row.tap()
        XCTAssertTrue(app.buttons["annotationsAheadToggle"].waitForExistence(timeout: 5))
        XCTAssertFalse(text("The butler did it").exists)
    }

    /// Task 0246: a sitting whose notes are all behind the reader has nothing to split: no marker,
    /// no ahead toggle, just the notes and "Open book".
    func testTeammateRowWhollyBehindTheReaderShowsNoMarker() {
        let app = launch(dark: false)
        app.buttons["updatesBellButton"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Sara · 2 notes'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let line = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'A very early line'")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["updatesOpenBookButton"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["annotationsYouAreHere"].exists)
        XCTAssertFalse(app.buttons["annotationsAheadToggle"].exists)
    }

    func testTeammateRowOffersTheBook() {
        let app = launch(dark: false)
        app.buttons["updatesBellButton"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Sara · 3 notes'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let open = app.buttons["updatesOpenBookButton"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()
        // The seeded placeholder book has no real pages, so the check is that the sheet hands over
        // to the reader (the real open-at-own-place path is the same `.book` destination).
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: open)
        waitForExpectations(timeout: 15)
        XCTAssertFalse(app.buttons["updatesBellButton"].isHittable, "the reader replaced the library")
    }

    /// Task 0234: a "new shared book" entry with no local copy opens the Shpindex library
    /// (here the sign-in flow, signed out), not a "was removed from this device" alert.
    func testTappingANewSharedBookOpensTheSharedLibraryNotARemovedAlert() {
        let app = launchApp(
            seed: .books, colorScheme: .light, resetPreferences: true,
            extraLaunchArguments: ["--seed-update-center", "-readerTheme", "paper"]
        )
        let bell = app.buttons["updatesBellButton"]
        XCTAssertTrue(bell.waitForHittable(timeout: 10))
        bell.tap()
        let shared = app.buttons.matching(NSPredicate(format: "label CONTAINS 'A book that was deleted'")).firstMatch
        XCTAssertTrue(shared.waitForExistence(timeout: 10))
        attach("3a-shared-book-row")
        shared.tap()
        XCTAssertTrue(
            app.navigationBars["Shpindex Account"].waitForExistence(timeout: 10),
            "the shared-library entry point should present after the updates sheet is gone"
        )
        XCTAssertFalse(app.alerts.firstMatch.exists, "no 'was removed' alert for a shared book")
        attach("3b-shared-book-opens-shpindex")
    }

    func testInboxDark() {
        let app = launch(dark: true)
        app.buttons["updatesBellButton"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "updateRow").firstMatch
            .waitForExistence(timeout: 10))
        attach("5-inbox-dark")
    }

    func testSettingsTogglesDefaultOnAndFlip() {
        let app = launch(dark: false)
        app.buttons["settingsToolbarButton"].tap()
        let shared = app.switches["updatesSharedBooksToggle"]
        let devices = app.switches["updatesMyDevicesToggle"]
        let problems = app.switches["updatesSyncProblemsToggle"]
        let teammates = app.switches["updatesTeammatesToggle"]
        for toggle in [shared, devices, teammates, problems] {
            var swipes = 0
            while !toggle.exists && swipes < 6 { app.swipeUp(); swipes += 1 }
            XCTAssertTrue(toggle.exists)
            XCTAssertEqual(toggle.value as? String, "1", "on by default")
        }
        attach("6-settings-toggles")
        for toggle in [shared, devices, teammates, problems] {
            flip(toggle)
            XCTAssertEqual(toggle.value as? String, "0")
            flip(toggle)
            XCTAssertEqual(toggle.value as? String, "1")
        }
    }

    /// The label spans the row; the switch sits at the trailing edge.
    private func flip(_ toggle: XCUIElement) {
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    }

    private func attach(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        if let dir = ProcessInfo.processInfo.environment["UPDATES_SHOT_DIR"] {
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }
}
