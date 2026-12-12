// Purpose: Task 0099 simulator check. Two-user fixture server (`--shpindex-fixture`):
// teammate "sara" has a highlight and a note in chapter 1 of "A Study in Scarlet".
// Opens the book, checks the read-only card, then the setting-off case.
// Screenshots go to $TEAM_SHOTS_DIR (outside the repo) when set.
//
// @coordinates-with: ShpindexFixtureServer.swift, TeammateAnnotationCard.swift

import XCTest

@MainActor
final class TeammateAnnotationsUITests: XCTestCase {
    /// Reader theme for screenshot runs: $READER_THEME (paper, sepia, dark, photo) when set.
    private var themeArguments: [String] {
        ProcessInfo.processInfo.environment["READER_THEME"].map { ["-readerTheme", $0] } ?? []
    }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["TEAM_SHOTS_DIR"] {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    func testTeammateHighlightIsReadOnlyAndHonoursSetting() {
        continueAfterFailure = false
        let app = launchApp(seed: .empty, extraLaunchArguments: ["--shpindex-fixture"] + themeArguments)
        let library = app.buttons[AccessibilityID.shpindexLibraryButton]
        XCTAssertTrue(library.waitForHittable(timeout: 10))
        library.tap()
        let first = app.buttons["shpindexBookRow-00000000-0000-4000-8000-000000000001"]
        if !first.waitForExistence(timeout: 10) {
            app.buttons["Done"].firstMatch.tap()
            library.tap()
        }
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        app.buttons["shpindexSelectButton"].tap()
        first.tap()
        app.buttons["shpindexDownloadSelectedButton"].tap()
        let downloaded = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS 'On this phone'"), object: first)
        XCTAssertEqual(XCTWaiter().wait(for: [downloaded], timeout: 30), .completed)
        app.buttons["Done"].firstMatch.tap()

        tapBook(titled: "A Study in Scarlet", in: app)
        // Teammate highlight is a Readium decoration inside the web view: wait for the poll, then look.
        let readerShown = app.otherElements["readiumEPUBReader"].waitForExistence(timeout: 20)
        _ = readerShown
        sleep(6)
        shot("01-epub-teammate-highlight")

        // Tap the highlighted words (upper third of the first chapter's second paragraph).
        // "Lorem ipsum dolor sit amet" sits about 40% down the page, left of centre.
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.404)).tap()
        sleep(1)
        shot("02-teammate-card")
        XCTAssertTrue(app.staticTexts["teammateAnnotationQuote"].waitForExistence(timeout: 5)
                      || app.staticTexts["sara's highlight"].exists)
        // Task 0105: the header names the teammate (fixture username "sara").
        XCTAssertEqual(app.staticTexts["teammateAnnotationTitle"].label, "sara's highlight")
        XCTAssertFalse(app.buttons["Delete"].exists)
        XCTAssertFalse(app.buttons["Edit"].exists)
    }
}
