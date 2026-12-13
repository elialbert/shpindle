// Purpose: Task 0158 — one UI test that drives read aloud end to end, guarding
// three regressions that passed unit tests and reached the phone:
// - #133: speech aborted out of memory on a huge text chunk (every utterance
//   handed to the engine must stay within TTSChunker.maxChunkLength);
// - #130: the lock-screen artwork closure was main-actor isolated and trapped
//   when MediaPlayer called it off the main thread;
// - #155: the speed stuck at 2x (the real slider must change the engine rate,
//   up and back down).
//
// Key decisions:
// - `--tts-test-mode` swaps in the mock synthesizer (no audio). The service,
//   chunker, speed slider, now-playing publisher and remote dispatch are real.
// - The app's render recorder logs what the engine was given (`utterance`
//   lines: length and rate) and the now-playing / remote results. The test waits
//   on those lines, never on speech duration.
// - The seeded book gets a cover in test mode so the now-playing info has art.
//
// @coordinates-with: TTSService.swift, TTSRemoteController.swift,
//   TTSControlBar.swift, ReaderRenderRecorder.swift (readAloudEngine)

import XCTest

final class ReaderRenderReadAloudSmokeTests: ReaderRenderTestCase {
    /// TTSChunker.maxChunkLength (UTF-16 units); the app is not importable here.
    private static let maxChunk = 3000

    func testReadAloudEndToEnd() throws {
        extraLaunchArguments = ["--tts-test-mode"]
        launch(position: "plain")
        openBook()

        // 1. Start: the chapter is longer than one chunk, and no chunk handed to
        //    the engine is larger than the limit (#133).
        let mark = events().count
        startReadAloud()
        let started = waitForEvents(after: mark, "read aloud to start and advance") { lines in
            lines.contains { $0.name == "utterance" }
                && lines.filter { $0.event == "tts" && $0.name == "spoken" }.count >= 4
        }
        let start = try XCTUnwrap(started.first { $0.event == "tts" && $0.name == "start" })
        XCTAssertGreaterThan(try XCTUnwrap(start.length), Self.maxChunk, "fixture text fits one chunk")
        let first = try XCTUnwrap(started.first { $0.name == "utterance" })
        XCTAssertGreaterThan(try XCTUnwrap(first.length), 0)
        XCTAssertLessThanOrEqual(try XCTUnwrap(first.length), Self.maxChunk, "oversized utterance (#133)")

        // 2. Now Playing: published with cover art, and the art closure runs
        //    off the main thread without trapping (#130).
        let playing = waitForEvents(after: mark, "now-playing info with art") { lines in
            lines.contains { $0.name == "nowPlaying" && $0.check == true }
                && lines.contains { $0.name == "artwork" }
        }
        XCTAssertEqual(playing.first { $0.name == "artwork" }?.check, true, "artwork closure returned no image")

        // 3. Speed through the real slider: up, then back down (#155).
        let initial = try XCTUnwrap(lastUtterance())
        let fast = try setSpeed(position: 0.95, after: "raising the speed")
        XCTAssertGreaterThan(fast.rate ?? 0, initial.rate ?? 0, "engine rate did not follow the slider up")
        let slow = try setSpeed(position: 0.2, after: "lowering the speed")
        XCTAssertLessThan(slow.rate ?? 1, fast.rate ?? 0, "engine rate stuck high (#155)")

        // 4. Pause / resume from the bar, and a remote command off the main thread.
        let pause = pauseButton()
        pause.tap()
        let resume = app.buttons["Resume"]
        XCTAssertTrue(resume.waitForExistence(timeout: 10), "bar did not show paused")
        let remoteMark = events().count
        app.buttons["Debug remote toggle"].tap()
        let remote = waitForEvents(after: remoteMark, "the remote toggle to resume speech") {
            $0.contains { $0.name == "remote" }
        }
        XCTAssertEqual(remote.first { $0.name == "remote" }?.detail, "speaking")
        XCTAssertTrue(pauseButton().waitForExistence(timeout: 10), "bar did not show speaking")
        // Speech advances after resuming.
        let resumedMark = events().count
        waitForEvents(after: resumedMark, "speech to advance after resume") {
            $0.contains { $0.event == "tts" && $0.name == "spoken" }
        }
        // A pause and resume from the bar, too.
        pauseButton().tap()
        XCTAssertTrue(resume.waitForExistence(timeout: 10))
        resume.tap()
        XCTAssertTrue(pauseButton().waitForExistence(timeout: 10))

        // 5. Still running; stop tears the bar down.
        XCTAssertEqual(app.state, .runningForeground, "app crashed")
        let stop = app.buttons.matching(NSPredicate(format: "label == 'Stop reading'")).firstMatch
        XCTAssertTrue(stop.waitForHittable(timeout: 10), "Stop button")
        stop.tap()
        XCTAssertTrue(stop.waitForDisappearance(timeout: 10), "bar still up after Stop")
        XCTAssertEqual(app.state, .runningForeground, "app crashed")
    }

    // MARK: - Helpers

    private var slider: XCUIElement {
        app.sliders.matching(NSPredicate(format: "label == 'Speech speed'")).firstMatch
    }

    private func pauseButton() -> XCUIElement { app.buttons["Pause"] }

    private func lastUtterance() -> RenderEvent? {
        events().last { $0.event == "tts" && $0.name == "utterance" }
    }

    /// TTSService.utteranceRate(forSpeed:): linear to 0.5, then up to 1.0 at 1.67.
    private func expectedEngineRate(forSpeed speed: Double) -> Double {
        let limit = 0.5, top = 1.67
        guard speed > limit else { return speed }
        return min(1.0, limit + (speed - limit) / (top - limit) * (1.0 - limit))
    }

    /// Moves the slider, then waits for the utterance the service restarts at the
    /// final setting: its speed is the slider's final value and its engine rate is
    /// the one that speed maps to, in the same event. Chunk changes and the
    /// intermediate restarts of the drag do not match.
    private func setSpeed(position: CGFloat, after what: String) throws -> RenderEvent {
        XCTAssertTrue(slider.waitForHittable(timeout: 10), "speed slider")
        let mark = events().count
        slider.adjust(toNormalizedSliderPosition: position)
        // Task 0213: the slider's value is the visible label ("1.3x"), as VoiceOver reads it.
        // It is the same text as the bar's speed label, and the engine speed must map to it.
        let value = "\(slider.value ?? "")"
        XCTAssertTrue(value.hasSuffix("x"), "slider value is not a speed label: \(value)")
        let shown = try XCTUnwrap(Double(value.dropLast()), "slider value is not a speed label: \(value)")
        // label = 0.5 + 1.5 * setting, rounded to 0.1x, so match the engine speed within half a step.
        let matches: (RenderEvent) -> Bool = {
            $0.event == "tts" && $0.name == "utterance"
                && abs((($0.speed ?? -9) * 1.5 + 0.5) - shown) < 0.051
                && abs(($0.rate ?? -1) - self.expectedEngineRate(forSpeed: $0.speed ?? -1)) < 0.01
        }
        let lines = waitForEvents(after: mark, "an utterance at speed \(value), after \(what)", timeout: 30) {
            $0.contains(where: matches)
        }
        return lines.last(where: matches)!
    }

    private func startReadAloud(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(showReaderHUD(in: app, at: blankOffset()), "HUD", file: file, line: line)
        let more = app.buttons["readerMoreButton"]
        XCTAssertTrue(more.waitForHittable(timeout: 15), "More button", file: file, line: line)
        more.tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] 'Read aloud'")).firstMatch
        XCTAssertTrue(row.waitForHittable(timeout: 12), "Read aloud row", file: file, line: line)
        row.tap()
    }
}
