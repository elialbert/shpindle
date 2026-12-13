// Purpose: Task 0180 — the recorder around the state machine: the idle timer
// (injected clock and sleep, so no real waits), background queuing and the push
// hook, force-quit recovery through the checkpoint on the next launch, and the
// first-open status. Everything it writes goes through the store off the main
// thread; `flushWrites()` waits for those writes.

import Foundation
import os
import Testing
@testable import Shpindle

final class ReadingTestClock: Sendable {
    private let lock: OSAllocatedUnfairLock<Date>
    init(_ start: Date) { lock = OSAllocatedUnfairLock(initialState: start) }
    var now: Date { lock.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { lock.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

@MainActor
@Suite("Reading session recorder (task 0180)")
struct ReadingSessionRecorderTests {
    private let key = "epub:\(String(repeating: "e", count: 64)):4096"
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let reader = UUID()

    private func makeRecorder(
        directory: URL? = nil, clock: ReadingTestClock, sleeper: ManualSleeper = ManualSleeper()
    ) -> ReadingSessionRecorder {
        let store = ReadingStatsStore(directory: directory, resolver: FakeReadingStatsResolver(), account: "acct-a")
        return ReadingSessionRecorder(
            store: store, now: { clock.now }, sleep: sleeper.sleep, checkpointInterval: 30, observeApp: false
        )
    }

    @Test("The idle timer closes a session after 5 quiet minutes, counting only active time")
    func idleTimer() async throws {
        let clock = ReadingTestClock(t0)
        let sleeper = ManualSleeper()
        let recorder = makeRecorder(clock: clock, sleeper: sleeper)
        recorder.readerOpened(fingerprintKey: key, hasRealPages: false, token: reader)
        recorder.readerPosition(totalProgression: 0.3, page: nil, token: reader)
        await sleeper.waitUntilSleeping()

        clock.advance(100)
        recorder.readerPosition(totalProgression: 0.32, page: nil, token: reader)   // moves the deadline to t0+400
        clock.advance(100)
        await sleeper.fireAll()                                     // t0+200: not idle, sleeps the rest
        await sleeper.waitUntilRequested(count: 2)
        #expect(recorder.machine.session != nil)
        #expect(await sleeper.requested.last == .seconds(200))

        clock.advance(201)
        await sleeper.waitUntilSleeping()
        await sleeper.fireAll()
        await pollUntil { await MainActor.run { recorder.machine.session == nil } }
        await recorder.flushWrites()
        let queued = await recorder.store.queuedSessions
        #expect(queued.count == 1)
        #expect(queued.first?.session.durationSeconds == 100)
        #expect(queued.first?.session.endProgression == 0.32)
        #expect(recorder.machine.book?.fingerprintKey == key)   // still in the reader
    }

    @Test("Background closes and queues the session and asks for a push")
    func backgroundQueuesAndPushes() async {
        let clock = ReadingTestClock(t0)
        let recorder = makeRecorder(clock: clock)
        var pushes = 0
        recorder.pushInBackground = { pushes += 1 }
        recorder.readerOpened(fingerprintKey: key, hasRealPages: false, token: reader)
        recorder.readerPosition(totalProgression: 0.5, page: nil, token: reader)
        clock.advance(90)
        recorder.readerActivity(token: reader)
        recorder.appDidEnterBackground()
        await recorder.flushWrites()
        await pollUntil { await MainActor.run { pushes == 1 } }
        #expect(pushes == 1)
        #expect(await recorder.store.queuedSessions.first?.session.durationSeconds == 90)
        #expect(await recorder.store.checkpoint == nil)

        // Foreground with the book still on screen starts a new session.
        recorder.appWillEnterForeground()
        #expect(recorder.machine.session != nil)
    }

    @Test("A force-quit mid-session is recovered on the next launch at the last checkpointed activity")
    func forceQuitRecovery() async throws {
        let directory = readingStatsTempDirectory()
        let clock = ReadingTestClock(t0)
        var recorder: ReadingSessionRecorder? = makeRecorder(directory: directory, clock: clock)
        recorder?.readerOpened(fingerprintKey: key, hasRealPages: false, token: reader)
        recorder?.readerPosition(totalProgression: 0.1, page: nil, token: reader)
        clock.advance(45)
        recorder?.readerPosition(totalProgression: 0.12, page: nil, token: reader)   // checkpoint (≥ 30 s)
        clock.advance(10)
        recorder?.readerPosition(totalProgression: 0.13, page: nil, token: reader)   // not yet checkpointed
        clock.advance(80)
        recorder?.readerPosition(totalProgression: 0.15, page: nil, token: reader)   // checkpoint again at +135
        await recorder?.flushWrites()
        let sessionId = try #require(recorder?.machine.session?.id)
        recorder = nil   // killed: no close, no background

        let relaunched = makeRecorder(directory: directory, clock: clock)
        await relaunched.flushWrites()
        let queued = await relaunched.store.queuedSessions
        #expect(queued.map(\.session.id) == [sessionId])
        #expect(queued.first?.session.durationSeconds == 135)
        #expect(queued.first?.session.endProgression == 0.15)
        #expect(await relaunched.store.checkpoint == nil)
    }

    @Test("A replaced reader's late onDisappear (same book) does not close the new reader's session")
    func staleCloseIgnored() {
        let clock = ReadingTestClock(t0)
        let recorder = makeRecorder(clock: clock)
        let old = UUID(), new = UUID()
        recorder.readerOpened(fingerprintKey: key, hasRealPages: false, token: old)
        recorder.readerOpened(fingerprintKey: key, hasRealPages: false, token: new)
        let session = recorder.machine.session?.id
        recorder.readerOpened(fingerprintKey: key, hasRealPages: false, token: new)   // repeated onAppear
        #expect(recorder.machine.session?.id == session)
        recorder.readerClosed(token: old)
        #expect(recorder.machine.session != nil)
        recorder.readerClosed(token: new)
        #expect(recorder.machine.session == nil)
    }

    @Test("A replaced reader's late position, tap or read-aloud never moves the new session (review #12)")
    func staleEventsIgnored() {
        let clock = ReadingTestClock(t0)
        let recorder = makeRecorder(clock: clock)
        let old = UUID()
        recorder.readerOpened(fingerprintKey: key, hasRealPages: false, token: old)
        recorder.readerOpened(fingerprintKey: key, hasRealPages: false, token: reader)
        recorder.readerPosition(totalProgression: 0.4, page: nil, token: reader)
        clock.advance(20)
        recorder.readerPosition(totalProgression: 0.9, page: nil, token: old)
        recorder.readerActivity(token: old)
        recorder.readAloudChanged(active: true, token: old)
        #expect(recorder.machine.session?.endProgression == 0.4)
        #expect(recorder.machine.session?.lastActivity == t0)
        #expect(recorder.machine.isReadingAloud == false)
    }

    @Test("A session read on its opening page alone keeps that position (review #10)")
    func openingPositionOnly() async {
        let clock = ReadingTestClock(t0)
        let recorder = makeRecorder(clock: clock)
        recorder.readerOpened(fingerprintKey: key, hasRealPages: true, token: reader)
        // What the reader reports at open (the PDF host now posts it on load).
        recorder.readerPosition(totalProgression: 0, page: 0, token: reader)
        clock.advance(90)
        recorder.readerActivity(token: reader)
        recorder.readerClosed(token: reader)
        await recorder.flushWrites()
        let queued = await recorder.store.queuedSessions
        #expect(queued.count == 1)
        #expect(queued.first?.session.startProgression == 0)
        #expect(queued.first?.session.endProgression == 0)
        #expect(queued.first?.session.pages == 1)
    }

    @Test("Continuous read-aloud keeps the activity time and checkpoint moving (review #11)")
    func readAloudHeartbeat() async throws {
        let clock = ReadingTestClock(t0)
        let sleeper = ManualSleeper()
        let recorder = makeRecorder(clock: clock, sleeper: sleeper)
        recorder.readerOpened(fingerprintKey: key, hasRealPages: false, token: reader)
        recorder.readerPosition(totalProgression: 0.2, page: nil, token: reader)
        recorder.readAloudChanged(active: true, token: reader)
        // Ten minutes of narration, no page turn, no tap.
        for _ in 0..<20 {
            await sleeper.waitUntilSleeping()
            clock.advance(30)
            await sleeper.fireAll()
        }
        await sleeper.waitUntilSleeping()
        await recorder.flushWrites()
        #expect(recorder.machine.session?.lastActivity == t0.addingTimeInterval(600))
        // A force-quit now loses at most one checkpoint interval.
        let checkpoint = try #require(await recorder.store.checkpoint)
        #expect(checkpoint.lastActivity >= t0.addingTimeInterval(570))
    }

    @Test("A status picked right after opening is never undone by the first-open write")
    func pickAfterOpenWins() async {
        let clock = ReadingTestClock(t0)
        let recorder = makeRecorder(clock: clock)
        recorder.readerOpened(fingerprintKey: key, hasRealPages: false, token: reader)
        let picked = await recorder.setStatus(.want, fingerprintKey: key)
        #expect(picked.status == .want)
        await recorder.flushWrites()
        #expect(await recorder.statusInfo(fingerprintKey: key).status == .want)
    }

    @Test("Opening a book with no status marks it reading from today")
    func firstOpenStatus() async {
        let clock = ReadingTestClock(t0)
        let recorder = makeRecorder(clock: clock)
        recorder.readerOpened(fingerprintKey: key, hasRealPages: false, token: reader)
        await recorder.flushWrites()
        let info = await recorder.store.statusInfo(fingerprintKey: key)
        #expect(info.status == .reading)
        #expect(info.startedAt == ReadingStatusDate.string(from: t0))
    }

    @Test("Reaching the end finishes a reading book from today, queued like a picked status")
    func finishAtEndFinishesReading() async {
        let clock = ReadingTestClock(t0)
        let recorder = makeRecorder(clock: clock)
        recorder.readerOpened(fingerprintKey: key, hasRealPages: false, token: reader)
        let info = await recorder.finishAtEnd(fingerprintKey: key)   // queued behind the first-open write
        #expect(info.status == .finished)
        #expect(info.finishedAt == ReadingStatusDate.string(from: t0))
        #expect(await recorder.statusInfo(fingerprintKey: key).status == .finished)
    }

    @Test("Reaching the end never replaces a status the user chose")
    func finishAtEndKeepsUserStatus() async {
        let clock = ReadingTestClock(t0)
        let recorder = makeRecorder(clock: clock)
        recorder.readerOpened(fingerprintKey: key, hasRealPages: false, token: reader)
        _ = await recorder.setStatus(.dnf, fingerprintKey: key)
        #expect(await recorder.finishAtEnd(fingerprintKey: key).status == .dnf)
        #expect(await recorder.statusInfo(fingerprintKey: key).status == .dnf)
    }

    @Test("A book set back to reading after finishing is not finished again by the same end")
    func setBackToReadingStaysReading() async {
        let clock = ReadingTestClock(t0)
        let recorder = makeRecorder(clock: clock)
        recorder.readerOpened(fingerprintKey: key, hasRealPages: false, token: reader)
        _ = await recorder.finishAtEnd(fingerprintKey: key)
        _ = await recorder.setStatus(.reading, fingerprintKey: key)
        let detector = ReadingEndDetector()
        #expect(!detector.positionChanged(0))
        #expect(detector.positionChanged(0.99))
        // The detector (once per reading) does not ask again for the same end.
        #expect(!detector.positionChanged(1))
        #expect(await recorder.statusInfo(fingerprintKey: key).status == .reading)
    }
}
