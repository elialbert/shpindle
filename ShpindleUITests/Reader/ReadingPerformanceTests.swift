import XCTest

/// Opt-in driver. The app writes JSONL using in-process clocks.
@MainActor
final class ReadingPerformanceTests: XCTestCase {
    private struct Sample: Decodable {
        let operation: String
        let completed: Bool
        let totalMs: Double
        let phasesMs: [String: Double]
    }

    private let environment = ProcessInfo.processInfo.environment
    private let app = XCUIApplication()
    private var output: URL!
    private var repetitions: Int { max(2, Int(environment["SHPINDLE_PERF_RUNS"] ?? "") ?? 5) }
    private var useLargeFixture: Bool { environment["SHPINDLE_PERF_FIXTURE_KIND"] == "large" }
    private var fixtureTitle: String { useLargeFixture ? "Large Performance Fixture" : "Reader Render Fixture" }
    private var destination: String { useLargeFixture ? "Chapter 2" : "Appendix" }
    private var back: XCUIElement { app.buttons[AccessibilityID.readerBackButton] }

    override func setUpWithError() throws {
        try XCTSkipUnless(environment["SHPINDLE_PERF_DIR"] != nil, "use scripts/perf-run.sh")
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDownWithError() throws {
        guard output != nil else { return }
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
    }

    func testOpens() throws {
        try start("opens", position: "ink", large: true, seedSavedPosition: true)
        for run in 0..<(repetitions * 2) {
            app.terminate()
            app.launchArguments = ["--uitesting", "--uitesting-no-seed"]
            app.launch()
            let first = run.isMultiple(of: 2) ? "Reader Render Fixture" : "Large Performance Fixture"
            let second = run.isMultiple(of: 2) ? "Large Performance Fixture" : "Reader Render Fixture"
            try open(first, as: "openCold")
            closeReader()
            try open(first, as: "openSame")
            closeReader()
            try open(second, as: "openDifferent")
        }
    }

    /// Task 0177: process-cold opens of the large fixture only, one per
    /// launch, so "Readium positions", the WebView phases (DEBUG
    /// `OpenBenchmark` marks in vendored Readium) and "navigator → location"
    /// are sampled without the small book or same-process reopens in between.
    func testLargeColdOpens() throws {
        try start("cold-opens", position: "ink", large: true, seedSavedPosition: true)
        for _ in 0..<repetitions {
            app.terminate()
            app.launchArguments = ["--uitesting", "--uitesting-no-seed"]
            app.launch()
            try open("Large Performance Fixture", as: "openCold")
        }
    }

    /// Every four launches cover both fixtures in both arms. Alternating the
    /// flag on each launch keeps neighbouring samples close in host load.
    func testOpenDifferentInterleaved() throws {
        try XCTSkipUnless(environment["SHPINDLE_PERF_INTERLEAVED"] == "1", "interleaved benchmark not requested")
        try start("interleaved-seed", position: "ink", large: true, seedSavedPosition: true)
        let directory = output.deletingLastPathComponent()
        let off = directory.appendingPathComponent("open-different-off.jsonl")
        let on = directory.appendingPathComponent("open-different-on.jsonl")
        for path in [off, on] where FileManager.default.fileExists(atPath: path.path) {
            try FileManager.default.removeItem(at: path)
        }
        let runsPerArmAndFixture = max(10, Int(environment["SHPINDLE_PERF_INTERLEAVED_RUNS"] ?? "") ?? 10)
        for run in 0..<(runsPerArmAndFixture * 4) {
            app.terminate()
            let enabled = run.isMultiple(of: 2)
            output = enabled ? on : off
            app.launchArguments = ["--uitesting", "--uitesting-no-seed"]
            app.launchEnvironment["SHPINDLE_BRIDGE"] = enabled ? "1" : "0"
            app.launchEnvironment["SHPINDLE_PERF_LOG"] = output.path
            app.launch()
            let largeSecond = run % 4 == 0 || run % 4 == 3
            let small = "Reader Render Fixture"
            let large = "Large Performance Fixture"
            try open(largeSecond ? small : large, as: "openCold")
            closeReader()
            try open(largeSecond ? large : small, as: "openDifferent")
        }
    }

    /// Task 0205: a kill in the background mid-book, then a launch that reopens
    /// it (`openRestore`, launch to page = `appInitToRestore` + total), against a
    /// normal cold open of the same book (`openCold`, `appInitToLibrary` + total).
    func testRelaunchRestores() throws {
        try start("relaunch", position: "ink", large: true, seedSavedPosition: true)
        // Task 0208: `SHPINDLE_PERF_AB=<app env var>` sets that variable to 1 on
        // every other iteration (those samples go to `large-relaunch-ab`), so
        // both arms see the same host load.
        let abVariable = environment["SHPINDLE_PERF_AB"].flatMap { $0.isEmpty ? nil : $0 }
        let onOutput = output!
        let abOutput = onOutput.deletingLastPathComponent().appendingPathComponent("large-relaunch-ab.jsonl")
        if abVariable != nil, FileManager.default.fileExists(atPath: abOutput.path) { try FileManager.default.removeItem(at: abOutput) }
        for run in 0..<repetitions {
            if let abVariable {
                let flagged = !run.isMultiple(of: 2)
                output = flagged ? abOutput : onOutput
                app.launchEnvironment["SHPINDLE_PERF_LOG"] = output.path
                app.launchEnvironment[abVariable] = flagged ? "1" : "0"
            }
            app.terminate()
            app.launchArguments = ["--uitesting", "--uitesting-no-seed"]
            app.launch()
            try open("Large Performance Fixture", as: "openCold")
            try turn(true, swipe: false)
            XCUIDevice.shared.press(.home)
            XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10)
                          || app.state == .runningBackgroundSuspended)
            // Let the background save land, as iOS does before it suspends us.
            Thread.sleep(forTimeInterval: 1)
            app.terminate()
            app.launchArguments = ["--uitesting", "--uitesting-no-seed", "--restore-open-book"]
            let count = samples().count
            app.launch()
            XCTAssertNotNil(waitForSample("openRestore", after: count, timeout: 30), "the launch reopens the book")
            closeReader()
        }
    }

    /// Task 0205: the footprint (`memory` samples, MB) along a reading session:
    /// launch to the library, open the large EPUB, 50 page turns, back to the
    /// library, open a PDF, back again, then the background.
    func testMemoryJourney() throws {
        try start("memory", position: "plain", large: true, seedSavedPosition: true,
                  extraArguments: ["--perf-seed-pdf"])
        for run in 0..<repetitions {
            if run > 0 {
                app.terminate()
                app.launchArguments = ["--uitesting", "--uitesting-no-seed"]
                app.launch()
            }
            try open("Large Performance Fixture", as: "openCold")
            let count = samples().count
            for turn in 0..<ReaderMemoryTurns.count {
                driveTurn(true, swipe: false)
                // A turn sample (in-chapter or across a chapter edge) before the next tap.
                let deadline = Date().addingTimeInterval(10)
                while samples().dropFirst(count).filter({ $0.operation.hasSuffix("Forward") }).count <= turn,
                      Date() < deadline {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                }
            }
            XCTAssertNotNil(waitForMemory("turns50", after: count, timeout: 10), "a mark after 50 turns")
            let closed = samples().count
            closeReader()
            XCTAssertNotNil(waitForMemory("readerClosed", after: closed, timeout: 10))
            let pdf = app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH 'bookCard_' AND label CONTAINS %@", "Performance PDF Fixture"
            )).firstMatch
            XCTAssertTrue(pdf.waitForHittable(timeout: 30))
            let pdfOpened = samples().count
            pdf.tap()
            XCTAssertNotNil(waitForMemory("readerOpen", after: pdfOpened, timeout: 30))
            let pdfClosed = samples().count
            closeReader()
            XCTAssertNotNil(waitForMemory("readerClosed", after: pdfClosed, timeout: 10))
            let left = samples().count
            XCUIDevice.shared.press(.home)
            XCTAssertNotNil(waitForMemory("background", after: left, timeout: 10))
            app.activate()
        }
    }

    private enum ReaderMemoryTurns { static let count = 50 }

    private func waitForMemory(_ point: String, after count: Int, timeout: TimeInterval) -> Sample? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let sample = samples().dropFirst(count).first(where: {
                $0.operation == "memory" && $0.phasesMs[point] != nil
            }) { return sample }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        } while Date() < deadline
        return nil
    }

    func testMultiChapterFixture() throws {
        try start("multi-chapter-opens", position: "plain", seed: "--seed-multi-chapter-epub")
        try open("Multi-Chapter EPUB Fixture", as: "openCold")
        for _ in 0..<repetitions {
            closeReader()
            try open("Multi-Chapter EPUB Fixture", as: "openSame")
        }
    }

    func testPlainTurns() throws { try turns(position: "plain", group: "plain-turns") }
    func testInkTurns() throws { try turns(position: "ink", group: "ink-turns") }
    func testHighlightedTurns() throws { try turns(position: "highlight", group: "highlight-turns") }
    func testLargeTurns() throws { try turns(position: "plain", group: "large-turns", large: true) }

    func testChapterTurns() throws {
        try start("chapter-turns", position: "plain", large: useLargeFixture)
        try open(fixtureTitle, as: "openCold")
        try contents(destination, hideHUD: true)
        var outcomes: [String: Int] = [:]
        let directions = [(false, false), (true, false), (false, true), (true, true)]
        for _ in 0..<(repetitions + 3) {
            for (forward, swipe) in directions {
                let operation = turnOperation(forward, swipe: swipe, chapter: true)
                let count = samples().count
                driveTurn(forward, swipe: swipe)
                if waitForSample(operation, after: count, timeout: 8, stopOnOtherTurn: true) != nil {
                    outcomes[operation, default: 0] += 1
                } else {
                    // Re-establish the boundary after an unexpected gesture or
                    // insufficiently settled spread. Keep only observed crossings.
                    try contents(destination, hideHUD: true)
                    break
                }
            }
            if outcomes.count == directions.count, outcomes.values.allSatisfy({ $0 >= repetitions }) { return }
        }
        XCTFail("Expected \(repetitions) crossings in each direction and gesture, got \(outcomes)")
    }

    /// Task 0178: the first turns straight after the page is shown, across the
    /// chapter edge, where the next spread must be loaded. Each run is a fresh
    /// launch on the last page of chapter 1; the turns start as soon as the
    /// open's sample lands (the page uncovered).
    func testTurnsRightAfterOpen() throws {
        try start("open-turns", position: "chapterEnd")
        for run in 0..<repetitions {
            if run > 0 {
                app.terminate()
                app.launchArguments = ["--uitesting", "--uitesting-no-seed"]
                app.launch()
            }
            let card = app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH 'bookCard_' AND label CONTAINS %@", "Reader Render Fixture"
            )).firstMatch
            XCTAssertTrue(card.waitForHittable(timeout: 30))
            try measure("openCold") { card.tap() }
            try measure("chapterTapForward") { driveTurn(true, swipe: false) }
            try measure("chapterTapBackward") { driveTurn(false, swipe: false) }
        }
    }

    func testJumps() throws {
        try start("jumps", position: "ink", large: useLargeFixture)
        try open(fixtureTitle, as: "openCold")
        for run in 0..<repetitions {
            try contents(destination)
            showHUD()
            app.buttons[AccessibilityID.readerContentsButton].tap()
            let tab = app.buttons[AccessibilityID.tocSheetBookmarksTab]
            XCTAssertTrue(tab.waitForHittable(timeout: 10))
            tab.tap()
            let bookmark = app.descendants(matching: .any).matching(
                NSPredicate(format: "identifier BEGINSWITH 'tocBookmarkRow-'")
            ).firstMatch
            try measure("annotation") {
                XCTAssertTrue(bookmark.waitForHittable(timeout: 10))
                bookmark.tap()
            }
            showHUD()
            let scrubber = app.descendants(matching: .any)["readingProgressScrubber"]
            XCTAssertTrue(scrubber.waitForHittable(timeout: 10))
            try measure("scrubber") {
                let start = scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5))
                let end = scrubber.coordinate(withNormalizedOffset: CGVector(dx: run.isMultiple(of: 2) ? 0.6 : 0.2, dy: 0.5))
                start.press(forDuration: 0.05, thenDragTo: end)
            }
            showHUD()
            app.buttons[AccessibilityID.readerSearchButton].tap()
            let field = app.textFields[AccessibilityID.searchTextField]
            XCTAssertTrue(field.waitForHittable(timeout: 45))
            let query = useLargeFixture ? "harbor" : "keeper"
            if field.value as? String != query {
                field.tap()
                field.typeText(query)
            }
            let hit = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'searchResult_'")).firstMatch
            XCTAssertTrue(hit.waitForHittable(timeout: 45))
            try measure("search") { hit.tap() }
        }
    }

    /// Task 0114: one `scrubberDrag` sample per slow drag, EPUB then PDF. A
    /// drag moves only the preview: it must ask for one jump, on release.
    /// `hostBodies` (reader host body evaluations during the drag) is logged
    /// for the before/after table; the unit tests gate it.
    func testScrubberDrags() throws {
        try start("scrubber-drags", position: "plain", extraArguments: ["--perf-seed-pdf"])
        try open(fixtureTitle, as: "openCold")
        try scrubberDrags()
        closeReader()
        let card = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'bookCard_' AND label CONTAINS %@", "Performance PDF Fixture"
        )).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 30))
        card.tap()
        XCTAssertTrue(app.otherElements[AccessibilityID.pdfReaderContainer].waitForExistence(timeout: 20))
        try scrubberDrags()
    }

    /// Asserts after every drag ran, so a regression still logs a full set.
    private func scrubberDrags() throws {
        var jumps: [Double] = []
        defer { XCTAssertEqual(jumps, Array(repeating: 1, count: repetitions), "jumps per drag") }
        for run in 0..<repetitions {
            showHUD()
            let scrubber = app.descendants(matching: .any)["readingProgressScrubber"]
            XCTAssertTrue(scrubber.waitForHittable(timeout: 10))
            let sample = try measure("scrubberDrag") {
                let start = scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
                let end = scrubber.coordinate(withNormalizedOffset: CGVector(dx: run.isMultiple(of: 2) ? 0.7 : 0.1, dy: 0.5))
                start.press(forDuration: 0.1, thenDragTo: end, withVelocity: 150, thenHoldForDuration: 0.1)
            }
            jumps.append(sample.phasesMs["jumps"] ?? -1)
        }
    }

    func testReopenAfterFontSizeRoundTrip() throws {
        try start("font-size-reopen", position: "plain")
        try open(fixtureTitle, as: "openCold")
        try changeFontSize(at: [0.25])
        closeReader()
        for _ in 0..<repetitions {
            try reportReopen("normal")
            try changeFontSize(at: [0.85, 0.25])
            closeReader()
            try reportReopen("round-trip")
            closeReader()
        }
    }

    private func changeFontSize(at fractions: [CGFloat]) throws {
        showHUD()
        app.buttons[AccessibilityID.readerSettingsButton].tap()
        let slider = fontSizeSlider()
        for fraction in fractions {
            try measure("fontSize") {
                slider.coordinate(withNormalizedOffset: CGVector(dx: fraction, dy: 0.5)).tap()
            }
        }
        let panel = app.otherElements[AccessibilityID.readerSettingsPanel]
        let start = panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.03))
        let end = panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9))
        for _ in 0..<2 where panel.exists {
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(panel.waitForDisappearance(timeout: 10))
    }

    private func reportReopen(_ scenario: String) throws {
        let sample = try open(fixtureTitle, as: "openSame")
        let phases = sample.phasesMs
        let path = phases["fastRefitMatch"] != nil ? "refit"
            : phases["slowPath"] != nil ? "slow" : "fast"
        print("FONT-SIZE-REOPEN \(scenario) total=\(sample.totalMs) location=\(phases["location"] ?? -1) path=\(path)")
    }

    func testSettings() throws {
        try start("settings", position: "ink", large: useLargeFixture)
        try open(fixtureTitle, as: "openCold")
        for run in 0..<repetitions {
            try measure("rotation") {
                XCUIDevice.shared.orientation = run.isMultiple(of: 2) ? .landscapeLeft : .portrait
            }
        }
        if !repetitions.isMultiple(of: 2) {
            try measure("rotation") { XCUIDevice.shared.orientation = .portrait }
        }
        showHUD()
        app.buttons[AccessibilityID.readerSettingsButton].tap()
        let panel = app.otherElements[AccessibilityID.readerSettingsPanel]
        XCTAssertTrue(panel.waitForExistence(timeout: 20))
        for run in 0..<repetitions {
            let theme = app.buttons[run.isMultiple(of: 2) ? "Sepia theme" : "Paper theme"]
            XCTAssertTrue(theme.waitForHittable(timeout: 10))
            try measure("theme") { theme.tap() }
        }
        let slider = fontSizeSlider()
        for run in 0..<repetitions {
            try measure("fontSize") {
                slider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
                    forDuration: 0.05,
                    thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: run.isMultiple(of: 2) ? 0.85 : 0.25, dy: 0.5))
                )
            }
        }
    }

    private func fontSizeSlider() -> XCUIElement {
        let panel = app.otherElements[AccessibilityID.readerSettingsPanel]
        let slider = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Font size")).firstMatch
        for _ in 0..<10 where !(slider.exists && slider.isHittable) {
            panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).press(
                forDuration: 0.05,
                thenDragTo: panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)),
                withVelocity: .slow, thenHoldForDuration: 0.2
            )
        }
        XCTAssertTrue(slider.waitForHittable(timeout: 10))
        return slider
    }

    /// Task 0090: long-press a word, wait for the selection menu, close it.
    func testSelectionMenuEPUB() throws {
        try openSelectionEPUB("selection-menu-epub")
        try selectWords(spots: [(0.2, 0.3), (0.35, 0.42), (0.25, 0.54)])
    }

    func testSelectionMenuPDF() throws {
        try openSelectionPDF("selection-menu-pdf")
        try selectWords(spots: [(0.25, 0.5), (0.5, 0.5), (0.7, 0.5)])
    }

    /// Task 0184: long-press a word, then drag on to extend the selection over lines.
    func testSelectionMenuLongEPUB() throws {
        try openSelectionEPUB("selection-menu-long-epub")
        try selectWords(spots: [(0.2, 0.3), (0.35, 0.42), (0.25, 0.54)], dragBy: 0.12)
    }

    func testSelectionMenuLongPDF() throws {
        try openSelectionPDF("selection-menu-long-pdf")
        try selectWords(spots: [(0.25, 0.45), (0.5, 0.45), (0.3, 0.5)], dragBy: 0.08)
    }

    private func openSelectionEPUB(_ group: String) throws {
        try start(group, position: "plain")
        try open(fixtureTitle, as: "openCold")
        XCTAssertTrue(app.webViews.staticTexts.element(boundBy: 1).waitForExistence(timeout: 45))
        Thread.sleep(forTimeInterval: 2)
    }

    private func openSelectionPDF(_ group: String) throws {
        try start(group, position: "plain", seed: "--seed-empty")
        app.open(try XCTUnwrap(URL(string: "shpindle-debug://seed?fixture=multi-page-pdf")))
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 30))
        card.tap()
        XCTAssertTrue(app.descendants(matching: .any)["pdfReaderContainer"].firstMatch.waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 2)
    }

    /// `dragBy` > 0: after the long press, drag that far down (normalized) to
    /// extend the selection before lifting.
    private func selectWords(spots: [(x: CGFloat, y: CGFloat)], dragBy: CGFloat = 0) throws {
        let close = app.buttons["selectionPopoverClose"]
        for run in 0..<(repetitions * 2) {
            let sample = try measure("selectionMenu") {
                let spot = spots[run % spots.count]
                if dragBy > 0 {
                    point(x: spot.x, y: spot.y).press(
                        forDuration: 0.8, thenDragTo: point(x: min(spot.x + 0.3, 0.85), y: spot.y + dragBy),
                        withVelocity: .slow, thenHoldForDuration: 0.1
                    )
                } else {
                    point(x: spot.x, y: spot.y).press(forDuration: 1.0)
                }
            }
            let length = app.staticTexts["selectionPopoverPreview"].label.count
            print("SELECTION-MENU chars=\(length) \(sample.phasesMs)")
            XCTAssertTrue(close.waitForHittable(timeout: 5))
            close.tap()
            XCTAssertTrue(close.waitForDisappearance(timeout: 5))
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    func testBackgroundReturn() throws { try returnToReader(killWebContent: false) }
    func testWebContentRecovery() throws { try returnToReader(killWebContent: true) }

    private func returnToReader(killWebContent: Bool) throws {
        try start(killWebContent ? "webcontent-recovery" : "foreground", position: "ink", large: useLargeFixture)
        try open(fixtureTitle, as: "openCold")
        let directory = try XCTUnwrap(output?.deletingLastPathComponent())
        let request = directory.appendingPathComponent("kill-request")
        let reply = directory.appendingPathComponent("kill-reply")
        for run in 0..<repetitions {
            XCUIDevice.shared.press(.home)
            XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10)
                          || app.state == .runningBackgroundSuspended)
            if killWebContent {
                let token = String(run)
                try token.write(to: request, atomically: true, encoding: .utf8)
                let ack = NSPredicate { _, _ in
                    (try? String(contentsOf: reply, encoding: .utf8)) == token
                }
                try XCTUnwrap(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ack, object: nil)],
                                               timeout: 15) == .completed ? true : nil, "WebContent kill acknowledgement")
            }
            let sample = try measure("foreground") { app.activate() }
            let age = try XCTUnwrap(sample.phasesMs["documentAge"])
            // A restarted visible document should have a new time origin.
            if killWebContent { XCTAssertLessThan(age, 5000) }
        }
    }

    private func turns(position: String, group: String, large: Bool = false) throws {
        try start(group, position: position, large: large)
        try open(large ? "Large Performance Fixture" : "Reader Render Fixture", as: "openCold")
        for _ in 0..<repetitions {
            try turn(true, swipe: false)
            try turn(false, swipe: false)
            try turn(true, swipe: true)
            try turn(false, swipe: true)
        }
    }

    private func turn(_ forward: Bool, swipe: Bool) throws {
        try measure(turnOperation(forward, swipe: swipe)) { driveTurn(forward, swipe: swipe) }
    }

    private func turnOperation(_ forward: Bool, swipe: Bool, chapter: Bool = false) -> String {
        let prefix = chapter ? (swipe ? "chapterSwipe" : "chapterTap") : (swipe ? "swipe" : "tap")
        return prefix + (forward ? "Forward" : "Backward")
    }

    private func driveTurn(_ forward: Bool, swipe: Bool) {
        if swipe {
            point(x: forward ? 0.8 : 0.2).press(forDuration: 0.01, thenDragTo: point(x: forward ? 0.2 : 0.8),
                                               withVelocity: .fast, thenHoldForDuration: 0)
        } else {
            point(x: forward ? 0.96 : 0.04).tap()
        }
    }

    private func contents(_ title: String, hideHUD: Bool = false) throws {
        showHUD()
        app.buttons[AccessibilityID.readerContentsButton].tap()
        let row = app.staticTexts[title]
        XCTAssertTrue(row.waitForHittable(timeout: 20))
        try measure("contents") { row.tap() }
        XCTAssertTrue(app.otherElements[AccessibilityID.tocSheet].waitForDisappearance(timeout: 10))
        if hideHUD, back.exists {
            point(x: 0.5, y: 0.78).tap()
            XCTAssertTrue(back.waitForDisappearance(timeout: 10))
        }
    }

    private func showHUD() {
        XCTAssertTrue(showReaderHUD(in: app, at: CGVector(dx: 0.5, dy: 0.78), timeout: 20))
    }

    private func closeReader() {
        showHUD()
        back.tap()
        XCTAssertTrue(back.waitForDisappearance(timeout: 10))
    }

    private func point(x: CGFloat, y: CGFloat = 0.5) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    private func start(
        _ group: String, position: String, large: Bool = false, seed: String = "--seed-reader-render",
        seedSavedPosition: Bool = false, extraArguments: [String] = []
    ) throws {
        let directory = try XCTUnwrap(environment["SHPINDLE_PERF_DIR"])
        let name = useLargeFixture ? "large-" + group : group
        output = URL(fileURLWithPath: directory).appendingPathComponent(name + ".jsonl")
        if FileManager.default.fileExists(atPath: output.path) { try FileManager.default.removeItem(at: output) }
        app.launchArguments = [
            "--uitesting", seed, "--render-position=\(position)", "--reader-default-layout=paged"
        ]
        if seedSavedPosition { app.launchArguments += ["--perf-seed-saved-position"] }
        app.launchArguments += extraArguments
        app.launchEnvironment["SHPINDLE_BRIDGE"] = environment["SHPINDLE_BRIDGE"]
        // Task 0195: `SHPINDLE_NO_WEBVIEW_PREWARM=1 scripts/perf-run.sh` measures opens without the pool.
        app.launchEnvironment["SHPINDLE_NO_WEBVIEW_PREWARM"] = environment["SHPINDLE_NO_WEBVIEW_PREWARM"]
        app.launchEnvironment["SHPINDLE_PERF_LOG"] = output.path
        if large {
            app.launchEnvironment["SHPINDLE_PERF_FIXTURE"] = URL(fileURLWithPath: directory)
                .appendingPathComponent("large.epub").path
        }
        app.launch()
    }

    @discardableResult
    private func open(_ title: String, as operation: String) throws -> Sample {
        let card = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'bookCard_' AND label CONTAINS %@", title
        )).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 30), title)
        let sample = try measure(operation) { card.tap() }
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 20))
        return sample
    }

    @discardableResult
    private func measure(_ operation: String, action: () -> Void) throws -> Sample {
        let count = samples().count
        action()
        return try XCTUnwrap(
            waitForSample(operation, after: count, timeout: 30),
            "waiting for \(operation), observed \(samples().dropFirst(count).map(\.operation))"
        )
    }

    private func waitForSample(
        _ operation: String, after count: Int, timeout: TimeInterval, stopOnOtherTurn: Bool = false
    ) -> Sample? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            let fresh = samples().dropFirst(count)
            if let sample = fresh.first(where: { $0.operation == operation && $0.completed }) { return sample }
            if stopOnOtherTurn, fresh.contains(where: {
                $0.operation.hasPrefix("chapter") || $0.operation.hasPrefix("tap") || $0.operation.hasPrefix("swipe")
            }) { return nil }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        } while Date() < deadline
        return nil
    }

    private func samples() -> [Sample] {
        (try? String(contentsOf: output, encoding: .utf8))?.split(separator: "\n").compactMap {
            try? JSONDecoder().decode(Sample.self, from: Data($0.utf8))
        } ?? []
    }
}
