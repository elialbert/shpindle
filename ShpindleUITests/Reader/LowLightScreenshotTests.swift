// Task 0152: captures the low-light screenshots the task's gates ask for, at
// brightness 0, 0.3 and 1.0 (DEBUG `EDGE_BRIGHTNESS_FAKE`; the simulator
// ignores real brightness). Not part of any test plan: it only runs when the
// runner gets `LOW_LIGHT_SHOTS` (pass `TEST_RUNNER_LOW_LIGHT_SHOTS=<dir>` to
// xcodebuild) and writes PNGs there, outside the repo.

import XCTest

@MainActor
final class LowLightScreenshotTests: XCTestCase {
    private static let levels: [(name: String, value: String)] = [("0", "0.0"), ("0.3", "0.3"), ("1.0", "1.0")]

    private var directory: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        guard let path = ProcessInfo.processInfo.environment["LOW_LIGHT_SHOTS"], !path.isEmpty else {
            throw XCTSkip("set TEST_RUNNER_LOW_LIGHT_SHOTS to capture the low-light screenshots")
        }
        directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        XCUIDevice.shared.orientation = .portrait
    }

    private func launch(_ arguments: [String], level: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting"] + arguments
        app.launchEnvironment["EDGE_BRIGHTNESS_FAKE"] = level
        app.launch()
        return app
    }

    private func save(_ name: String, level: String) throws {
        let data = XCUIScreen.main.screenshot().pngRepresentation
        try data.write(to: directory.appendingPathComponent("\(name)-b\(level).png"))
    }

    /// A fixed pause for fades and web content to finish drawing (capture tool
    /// only, never a regression check): waits for a state the app never reaches.
    private func settle(_ app: XCUIApplication, seconds: TimeInterval = 2) {
        _ = app.wait(for: .notRunning, timeout: seconds)
    }

    private func openFirstBook(_ app: XCUIApplication, titled title: String? = nil) {
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bookCard_'"))
        let card = title.map { t in cards.matching(NSPredicate(format: "label CONTAINS %@", t)).firstMatch }
            ?? cards.firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 30), "book card")
        card.tap()
    }

    func testEPUBPagesChromeAndSettings() throws {
        for level in Self.levels {
            var app = launch(["--seed-reader-render", "--render-position=link"], level: level.value)
            openFirstBook(app)
            XCTAssertTrue(app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 30))
            settle(app, seconds: 3)
            try save("epub-links", level: level.name)
            XCTAssertTrue(showReaderHUD(in: app))
            settle(app)
            try save("reader-chrome", level: level.name)
            app.buttons["readerDisplayButton"].tap()
            settle(app)
            try save("settings-sheet", level: level.name)
            app.terminate()

            app = launch(["--seed-reader-render", "--render-position=image"], level: level.value)
            openFirstBook(app)
            XCTAssertTrue(app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 30))
            settle(app, seconds: 3)
            try save("epub-image", level: level.name)
            // Review r1 #5: the full-screen image viewer dims too.
            let picture = app.webViews.images.firstMatch
            if picture.waitForExistence(timeout: 10) {
                picture.tap()
                if app.otherElements["epubImageViewer"].waitForExistence(timeout: 10) {
                    settle(app)
                    try save("image-viewer", level: level.name)
                }
            }
            app.terminate()
        }
    }

    /// Task 0157: highlight washes (every colour), ink, and both popovers.
    func testHighlightsInkAndPopovers() throws {
        for level in Self.levels {
            var app = launch(["--seed-reader-render", "--render-position=highlight"], level: level.value)
            openFirstBook(app)
            XCTAssertTrue(app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 30))
            settle(app, seconds: 3)
            try save("highlights-all-colours", level: level.name)
            // The highlight-action popover: tap highlighted text.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.216)).tap()
            settle(app)
            try save("popover-highlight-action", level: level.name)
            app.terminate()

            app = launch(["--seed-reader-render", "--render-position=plain"], level: level.value)
            openFirstBook(app)
            let text = app.webViews.staticTexts.firstMatch
            XCTAssertTrue(text.waitForExistence(timeout: 30))
            settle(app, seconds: 3)
            // The selection popover: press and hold a word.
            text.press(forDuration: 1.2)
            settle(app)
            try save("popover-selection", level: level.name)
            app.terminate()

            app = launch(["--seed-reader-render", "--render-position=ink"], level: level.value)
            openFirstBook(app)
            XCTAssertTrue(app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 30))
            settle(app, seconds: 3)
            try save("ink-page", level: level.name)
            app.terminate()
        }
    }

    /// Task 0224: the ornament book's first page (a section-break image, the same bar as a
    /// CSS background, a large plate), Dark theme at each level, without (`before`, the DEBUG
    /// `--low-light-no-blend` switch: the pre-0224 page at offset 0) and with the blend, then
    /// Paper theme at full brightness (unchanged).
    func testOrnamentPage() throws {
        let book = ["--seed-reader-render", "--render-book=ornament", "--render-position=ornament"]
        for level in Self.levels {
            for (variant, extra) in [("before", ["--low-light-no-blend"]), ("after", [String]())] {
                let app = launch(book + extra, level: level.value)
                openFirstBook(app)
                XCTAssertTrue(app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 30))
                settle(app, seconds: 3)
                try save("ornament-dark-\(variant)", level: level.name)
                if level.value == "1.0" && variant == "after" {
                    XCTAssertTrue(showReaderHUD(in: app))
                    app.buttons["readerDisplayButton"].tap()
                    let paper = app.buttons["Paper theme"]
                    XCTAssertTrue(paper.waitForHittable(timeout: 10))
                    paper.tap()
                    // Dismiss the sheet by tapping the page above it, then let the HUD fade.
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
                    settle(app)
                    if app.buttons["readerDisplayButton"].exists {
                        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
                    }
                    settle(app, seconds: 3)
                    try save("ornament-paper", level: level.name)
                }
                app.terminate()
            }
        }
    }

    func testPDFPage() throws {
        for level in Self.levels {
            let app = launch(["--seed-reader-render", "--perf-seed-pdf"], level: level.value)
            openFirstBook(app, titled: "Performance PDF")
            XCTAssertTrue(app.descendants(matching: .any)["pdfReaderContainer"].firstMatch
                .waitForExistence(timeout: 30))
            settle(app, seconds: 3)
            try save("pdf-page", level: level.name)
            app.terminate()
        }
    }

    func testLibraryGridAndList() throws {
        for level in Self.levels {
            let app = launch(["--seed-books", "--seed-in-progress", "--force-dark", "--reset-preferences"], level: level.value)
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bookCard_'"))
                .firstMatch.waitForExistence(timeout: 30))
            settle(app)
            try save("library-grid", level: level.name)
            app.buttons["libraryMoreMenuButton"].tap()
            let toggle = app.buttons["viewModeToggle"]
            XCTAssertTrue(toggle.waitForHittable(timeout: 10))
            toggle.tap()
            settle(app)
            try save("library-list", level: level.name)
            app.terminate()
        }
    }
}
