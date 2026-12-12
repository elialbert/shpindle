// Purpose: Task 0057 — page-turn timing on the simulator. Taps through the
// render fixture and summarises the lines `PageTurnTrace` writes. Skipped
// unless asked for; it measures and never fails on a slow machine.
//
//   TEST_RUNNER_SHPINDLE_TURN_BENCH=1 \
//   TEST_RUNNER_SHPINDLE_TURN_OUT=/path/turns.jsonl \
//     scripts/run-tests.sh --only ShpindleUITests/PageTurnBenchmarkTests
//
// Add TEST_RUNNER_SHPINDLE_TURN_SWIPE=1 to turn by swiping instead of tapping.
// Set TEST_RUNNER_SHPINDLE_PERF_FIXTURE to a generated EPUB for preload measurement.
//
// @coordinates-with: PageTurnTrace.swift, scripts/summarize-turns.py

import XCTest

@MainActor
final class PageTurnBenchmarkTests: XCTestCase {
    // From the inked page this stays short of the fixture's highlighted pages,
    // so every edge tap is a plain turn.
    private static let turnsEachWay = 10
    private static let rounds = 2

    func testPageTurnTiming() throws {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["SHPINDLE_TURN_BENCH"] == "1", "benchmark not requested")
        let log = environment["SHPINDLE_TURN_OUT"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("turns-\(UUID()).jsonl")

        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--seed-reader-render", "--render-position=ink"]
        app.launchEnvironment["SHPINDLE_TURN_LOG"] = log.path
        app.launchEnvironment["SHPINDLE_BRIDGE"] = environment["SHPINDLE_BRIDGE"]
        let fixture = environment["SHPINDLE_PERF_FIXTURE"]
        app.launchEnvironment["SHPINDLE_PERF_FIXTURE"] = fixture
        app.launch()
        defer { app.terminate() }

        let card = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'bookCard_' AND label CONTAINS %@",
                        fixture == nil ? "Reader Render Fixture" : "Large Performance Fixture")
        ).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 30), "book card")
        card.tap()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 60), "page")

        let start = lines(in: log)
        let forward = app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5))
        let back = app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.5))
        // The first turn waits for the restore cover to lift.
        let opened = Date().addingTimeInterval(60)
        while lines(in: log) == start, Date() < opened {
            forward.tap()
            _ = waitForLine(in: log, beyond: start, timeout: 2)
        }
        let swipes = environment["SHPINDLE_TURN_SWIPE"] == "1"
        let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        for isForward in Array(repeating: [true, false], count: Self.rounds).flatMap({ $0 }) {
            for _ in 0..<Self.turnsEachWay {
                let before = lines(in: log)
                if swipes {
                    let (from, to) = isForward ? (right, left) : (left, right)
                    from.press(forDuration: 0.01, thenDragTo: to)
                } else {
                    (isForward ? forward : back).tap()
                }
                XCTAssertTrue(waitForLine(in: log, beyond: before, timeout: 30), "turn was not logged")
            }
        }
    }

    private func lines(in url: URL) -> Int {
        (try? String(contentsOf: url, encoding: .utf8))?.split(separator: "\n").count ?? 0
    }

    private func waitForLine(in url: URL, beyond count: Int, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while lines(in: url) <= count {
            if Date() > deadline { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return true
    }
}
