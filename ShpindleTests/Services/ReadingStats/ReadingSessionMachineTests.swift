// Purpose: Task 0180 — the reading-session state machine: when a session opens
// and closes (foreground, background, leaving the reader, 5 idle minutes,
// read-aloud), how long it counts, and which sessions are dropped. Time is an
// argument, so nothing here waits.

import Foundation
import Testing
@testable import Shpindle

@Suite("Reading session state machine (task 0180)")
struct ReadingSessionMachineTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let epub = ReadingSessionBook(fingerprintKey: "epub:\(String(repeating: "a", count: 64)):10", hasRealPages: false)
    private let pdf = ReadingSessionBook(fingerprintKey: "pdf:\(String(repeating: "b", count: 64)):10", hasRealPages: true)

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    private func closed(_ events: [ReadingSessionEvent]) -> [ClosedReadingSession] {
        events.compactMap { event in
            if case .ended(_, let closed, _) = event { return closed }
            return nil
        }
    }

    private func reasons(_ events: [ReadingSessionEvent]) -> [ReadingSessionEndReason] {
        events.compactMap { event in
            if case .ended(_, _, let reason) = event { return reason }
            return nil
        }
    }

    @Test("Opening a book in the foreground starts a session; leaving closes it with active time")
    func openAndLeave() throws {
        var machine = ReadingSessionMachine()
        let started = machine.open(epub, now: t0)
        #expect(started.count == 1)
        guard case .started = started.first else { Issue.record("no start"); return }
        _ = machine.position(totalProgression: 0.40, page: nil, now: at(1))
        _ = machine.position(totalProgression: 0.42, page: nil, now: at(120))
        _ = machine.position(totalProgression: 0.45, page: nil, now: at(240))
        let session = try #require(closed(machine.close(now: at(300))).first)
        #expect(session.durationSeconds == 300)
        #expect(session.startProgression == 0.40)
        #expect(session.endProgression == 0.45)
        #expect(session.pages == nil)   // EPUB: the server estimates pages
        #expect(machine.session == nil)
        #expect(machine.book == nil)
    }

    @Test("Sessions under a minute are dropped")
    func shortSessionDropped() {
        var machine = ReadingSessionMachine()
        _ = machine.open(epub, now: t0)
        _ = machine.position(totalProgression: 0.1, page: nil, now: at(1))
        let events = machine.close(now: at(59))
        #expect(reasons(events) == [.leftReader])
        #expect(closed(events).isEmpty)
    }

    @Test("A session that never saw a position is dropped")
    func noPositionDropped() {
        var machine = ReadingSessionMachine()
        _ = machine.open(epub, now: t0)
        #expect(closed(machine.close(now: at(600))).isEmpty)
    }

    @Test("Five idle minutes close the session at its last activity; the next turn starts a new one")
    func idleCloses() throws {
        var machine = ReadingSessionMachine()
        _ = machine.open(epub, now: t0)
        _ = machine.position(totalProgression: 0.2, page: nil, now: at(10))
        _ = machine.position(totalProgression: 0.25, page: nil, now: at(200))
        #expect(machine.idleDeadline == at(500))
        #expect(machine.tick(now: at(499)).isEmpty)        // not yet idle
        let events = machine.tick(now: at(501))
        #expect(reasons(events) == [.idle])
        let first = try #require(closed(events).first)
        #expect(first.durationSeconds == 200)               // idle time is not reading time
        #expect(machine.session == nil)
        #expect(machine.idleDeadline == nil)

        // Still in the reader: the next page turn starts a fresh session from here.
        let resumed = machine.position(totalProgression: 0.26, page: nil, now: at(900))
        guard case .started(let open) = resumed.first else { Issue.record("no restart"); return }
        #expect(open.startProgression == 0.26)
        #expect(open.id != first.id)
    }

    @Test("A turn after a long gap with no timer tick splits the session instead of counting the gap")
    func lateTurnSplits() throws {
        var machine = ReadingSessionMachine()
        _ = machine.open(epub, now: t0)
        _ = machine.position(totalProgression: 0.5, page: nil, now: at(0))
        _ = machine.position(totalProgression: 0.51, page: nil, now: at(100))
        let events = machine.position(totalProgression: 0.52, page: nil, now: at(1000))
        #expect(reasons(events) == [.idle])
        #expect(try #require(closed(events).first).durationSeconds == 100)
        #expect(machine.session?.startedAt == at(1000))
    }

    @Test("Taps count as activity")
    func tapsKeepItAlive() {
        var machine = ReadingSessionMachine()
        _ = machine.open(epub, now: t0)
        _ = machine.position(totalProgression: 0.5, page: nil, now: at(0))
        _ = machine.activity(now: at(280))
        #expect(machine.tick(now: at(400)).isEmpty)
        #expect(machine.idleDeadline == at(580))
    }

    @Test("Read-aloud playing is activity: no idle close while it speaks")
    func readAloudCounts() throws {
        var machine = ReadingSessionMachine()
        _ = machine.open(epub, now: t0)
        _ = machine.position(totalProgression: 0.3, page: nil, now: at(0))
        _ = machine.readAloud(active: true, now: at(10))
        #expect(machine.idleDeadline == nil)
        #expect(machine.tick(now: at(3000)).isEmpty)
        _ = machine.readAloud(active: false, now: at(3600))
        #expect(machine.idleDeadline == at(3900))
        let session = try #require(closed(machine.close(now: at(3700))).first)
        #expect(session.durationSeconds == 3700)
    }

    @Test("Background closes the session; foreground with the book still open starts a new one")
    func backgroundForeground() throws {
        var machine = ReadingSessionMachine()
        _ = machine.open(epub, now: t0)
        _ = machine.position(totalProgression: 0.10, page: nil, now: at(5))
        _ = machine.position(totalProgression: 0.12, page: nil, now: at(170))
        let background = machine.background(now: at(180))
        #expect(reasons(background) == [.background])
        #expect(try #require(closed(background).first).durationSeconds == 180)
        // Nothing records while in the background.
        #expect(machine.position(totalProgression: 0.2, page: nil, now: at(300)).isEmpty)
        #expect(machine.session == nil)

        let foreground = machine.foreground(now: at(3600))
        guard case .started(let open) = foreground.first else { Issue.record("no start"); return }
        #expect(open.startedAt == at(3600))
        #expect(open.startProgression == 0.2)   // where the reader is now
    }

    @Test("Background long after the last activity counts only up to it")
    func backgroundAfterIdle() throws {
        var machine = ReadingSessionMachine()
        _ = machine.open(epub, now: t0)
        _ = machine.position(totalProgression: 0.1, page: nil, now: at(0))
        _ = machine.position(totalProgression: 0.11, page: nil, now: at(90))
        let session = try #require(closed(machine.background(now: at(5000))).first)
        #expect(session.durationSeconds == 90)
    }

    @Test("Foreground without a book open starts nothing")
    func foregroundWithoutBook() {
        var machine = ReadingSessionMachine()
        _ = machine.background(now: t0)
        #expect(machine.foreground(now: at(10)).isEmpty)
        #expect(machine.session == nil)
    }

    @Test("Opening a book in the background waits for the foreground")
    func openInBackground() {
        var machine = ReadingSessionMachine()
        _ = machine.background(now: t0)
        #expect(machine.open(epub, now: at(1)).isEmpty)
        guard case .started = machine.foreground(now: at(2)).first else { Issue.record("no start"); return }
    }

    @Test("Opening another book closes the first")
    func bookChange() throws {
        var machine = ReadingSessionMachine()
        _ = machine.open(epub, now: t0)
        _ = machine.position(totalProgression: 0.3, page: nil, now: at(1))
        let events = machine.open(pdf, now: at(120))
        #expect(reasons(events) == [.bookChanged])
        #expect(try #require(closed(events).first).fingerprintKey == epub.fingerprintKey)
        #expect(machine.session?.book == pdf)
    }

    @Test("PDF sessions count distinct pages shown, capped at one per 6 s")
    func pdfPages() throws {
        var machine = ReadingSessionMachine()
        _ = machine.open(pdf, now: t0)
        for (index, page) in [10, 11, 12, 11, 13].enumerated() {
            _ = machine.position(totalProgression: Double(page) / 100, page: page, now: at(Double(index) * 30))
        }
        let session = try #require(closed(machine.close(now: at(150))).first)
        #expect(session.pages == 4)
        #expect(session.startProgression == 0.10)
        #expect(session.endProgression == 0.13)

        // Flicking through 30 pages in a minute counts at most 10.
        var fast = ReadingSessionMachine()
        _ = fast.open(pdf, now: t0)
        for page in 0..<30 { _ = fast.position(totalProgression: Double(page) / 100, page: page, now: at(Double(page) * 2)) }
        let flicked = try #require(closed(fast.close(now: at(60))).first)
        #expect(flicked.pages == 10)
    }

    @Test("A day-long session is split at 86400 s")
    func maximumLength() throws {
        var machine = ReadingSessionMachine()
        _ = machine.open(epub, now: t0)
        _ = machine.readAloud(active: true, now: at(0))
        _ = machine.position(totalProgression: 0.1, page: nil, now: at(1))
        let events = machine.position(totalProgression: 0.9, page: nil, now: at(86_400))
        #expect(reasons(events) == [.maximumLength])
        #expect(try #require(closed(events).first).durationSeconds == 86_400)
        #expect(machine.session?.startedAt == at(86_400))
    }

    @Test("Past the cap the timer cuts exactly at 86400 s and the rest goes to the next session (review #11)")
    func capSplitKeepsTheExcess() throws {
        var machine = ReadingSessionMachine()
        _ = machine.open(epub, now: t0)
        _ = machine.position(totalProgression: 0.1, page: nil, now: at(0))
        _ = machine.readAloud(active: true, now: at(0))
        // The timer looks 500 s after the cap (narration all along).
        let events = machine.tick(now: at(86_900))
        #expect(reasons(events) == [.maximumLength])
        #expect(try #require(closed(events).first).durationSeconds == 86_400)
        let next = try #require(machine.session)
        #expect(next.startedAt == at(86_400))
        #expect(next.lastActivity == at(86_900))
        _ = machine.readAloud(active: false, now: at(86_900))
        let rest = machine.close(now: at(86_900))
        #expect(try #require(closed(rest).first).durationSeconds == 500)
    }

    @Test("Without narration the timer's cut does not count quiet time as reading")
    func capSplitWithoutNarration() throws {
        var machine = ReadingSessionMachine(rules: ReadingSessionRules(idleTimeout: 300, maximumDuration: 1000))
        _ = machine.open(epub, now: t0)
        for second in stride(from: 0.0, through: 950, by: 190) {   // a turn every 190 s, last one at 950
            _ = machine.position(totalProgression: 0.1 + second / 10_000, page: nil, now: at(second))
        }
        let events = machine.tick(now: at(1100))
        #expect(try #require(closed(events).first).durationSeconds == 1000)
        #expect(machine.session?.lastActivity == at(1000))
    }

    @Test("Progressions are clamped to [0, 1] and non-finite ones ignored")
    func progressionBounds() throws {
        var machine = ReadingSessionMachine()
        _ = machine.open(epub, now: t0)
        _ = machine.position(totalProgression: -0.2, page: nil, now: at(1))
        _ = machine.position(totalProgression: .nan, page: nil, now: at(2))
        _ = machine.position(totalProgression: 1.4, page: nil, now: at(100))
        let session = try #require(closed(machine.close(now: at(100))).first)
        #expect(session.startProgression == 0)
        #expect(session.endProgression == 1)
    }

    @Test("A force-quit checkpoint closes at its last activity")
    func recovery() throws {
        let machine = ReadingSessionMachine()
        let open = OpenReadingSession(
            id: UUID(), book: epub, startedAt: t0, lastActivity: at(420),
            startProgression: 0.1, endProgression: 0.2
        )
        let session = try #require(machine.recover(open))
        #expect(session.id == open.id)
        #expect(session.durationSeconds == 420)
        var short = open
        short.lastActivity = at(30)
        #expect(machine.recover(short) == nil)
    }
}
