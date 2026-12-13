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
        let store = ReadingStatsStore(directory: directory, resolver: FakeReadingStatsResolver())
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
        recorder.readerPosition(totalProgression: 0.3, page: nil)
        await sleeper.waitUntilSleeping()

        clock.advance(100)
        recorder.readerPosition(totalProgression: 0.32, page: nil)   // moves the deadline to t0+400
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
        recorder.readerPosition(totalProgression: 0.5, page: nil)
        clock.advance(90)
        recorder.readerActivity()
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
        recorder?.readerPosition(totalProgression: 0.1, page: nil)
        clock.advance(45)
        recorder?.readerPosition(totalProgression: 0.12, page: nil)   // checkpoint (≥ 30 s)
        clock.advance(10)
        recorder?.readerPosition(totalProgression: 0.13, page: nil)   // not yet checkpointed
        clock.advance(80)
        recorder?.readerPosition(totalProgression: 0.15, page: nil)   // checkpoint again at +135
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
}
