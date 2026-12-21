// Purpose: Task 0243 — the replay harness runs, and on its synthetic fixture
// the new estimator beats the 0108 one on error and jumpiness. The real-data
// scores (Eli's sessions, never committed) are in
// docs/subsystems/reading-time-estimate.md; scripts/reading-eval.sh runs them.

import Foundation
import Testing
@testable import Shpindle

@Suite("ReadingTimeReplay (0243)")
struct ReadingTimeReplayTests {
    static let sessions = ReadingSessionCSV.parse(ReadingTimeReplay.syntheticFixture)

    @Test func fixtureParses() throws {
        #expect(Self.sessions.count == 36)
        #expect(Set(Self.sessions.map(\.book)) == ["synth-a", "synth-b"])
        let first = try #require(Self.sessions.first)
        #expect(first.duration == 420 && first.pages == 10.65)
        #expect(ReadingSessionCSV.parseDate("2026-12-13 17:54:24+00") != nil)
        #expect(ReadingSessionCSV.parse("not,a,header\n1,2,3").isEmpty)
    }

    @Test(arguments: ReadingTimeReplay.PageTimes.allCases)
    func newEstimatorBeatsTheLegacyOne(_ mode: ReadingTimeReplay.PageTimes) {
        var options = ReadingTimeReplay.Options()
        options.pageTimes = mode
        let scores = ReadingTimeReplay.compare(
            [LegacyPaceModel(), CurrentPaceModel(name: "new")], sessions: Self.sessions, options: options)
        let legacy = scores[0], new = scores[1]
        #expect(new.predictions > 20 && new.predictions == legacy.predictions)
        #expect(new.session < legacy.session)
        #expect(new.remaining < legacy.remaining)
        #expect(new.chunk < legacy.chunk)
        #expect(new.labelChanges < legacy.labelChanges)
        #expect(new.rises < legacy.rises)
        #expect(new.p90TurnJump < legacy.p90TurnJump)
    }

    @Test func replayIsDeterministic() {
        let options = ReadingTimeReplay.Options()
        let a = ReadingTimeReplay.score(CurrentPaceModel(name: "a"), sessions: Self.sessions, options: options).0
        let b = ReadingTimeReplay.score(CurrentPaceModel(name: "b"), sessions: Self.sessions, options: options).0
        #expect(a.session == b.session && a.turnJump == b.turnJump && a.turns == b.turns)
    }
}
