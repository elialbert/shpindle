// Purpose: Task 0180 — feeds reader and app events into `ReadingSessionMachine`
// and hands the results to `ReadingStatsStore` off the main thread.
//
// Key decisions:
// - Off the reading path: a page turn or tap costs a few comparisons and a
//   timestamp. Every write (checkpoint, closed session, status) goes through
//   one ordered stream consumed by a background task, never awaited by the UI.
// - The open session is checkpointed when it starts and then at most every
//   `checkpointInterval`, so a force-quit loses at most that much reading time;
//   the next launch closes the checkpoint at its last activity.
// - One idle timer per session: it sleeps until the idle deadline, and if a
//   turn moved the deadline it sleeps the remainder. Clock and sleep are
//   injected, so tests drive it without real waits.
// - Logs carry session UUIDs, book keys, durations and progressions only.
//
// @coordinates-with: ReadingSessionMachine.swift, ReadingStatsStore.swift,
//   ReaderContainerView.swift (events), ShpindleApp.swift (creation)

import Foundation
import OSLog
import SwiftUI
import UIKit

@MainActor
final class ReadingSessionRecorder {
    typealias Now = @Sendable () -> Date

    let store: ReadingStatsStore
    private(set) var machine: ReadingSessionMachine
    private let now: Now
    private let sleep: DebounceSleep
    private let checkpointInterval: TimeInterval
    private let logger = Logger(subsystem: "com.elialbert.shpindle", category: "ReadingSessions")
    private var idleTimer: Task<Void, Never>?
    private var lastCheckpoint: Date?
    private let writes: AsyncStream<Write>.Continuation
    private var writer: Task<Void, Never>?
    private var observers: [any NSObjectProtocol] = []
    /// A session closed while the app is in the background: push it before iOS suspends us.
    var pushInBackground: (@MainActor () -> Void)?

    private enum Write: Sendable {
        case recover
        case checkpoint(OpenReadingSession)
        case ended(OpenReadingSession, ClosedReadingSession?, background: Bool)
        case bookOpened(String, today: String)
        case barrier(@Sendable () -> Void)
    }

    init(
        store: ReadingStatsStore,
        rules: ReadingSessionRules = .init(),
        now: @escaping Now = { Date() },
        sleep: @escaping DebounceSleep = DebounceSleeper.system,
        checkpointInterval: TimeInterval = 30,
        observeApp: Bool = true
    ) {
        self.store = store
        self.machine = ReadingSessionMachine(rules: rules)
        self.now = now
        self.sleep = sleep
        self.checkpointInterval = checkpointInterval
        let (stream, continuation) = AsyncStream<Write>.makeStream()
        writes = continuation
        let rules = machine.rules
        writer = Task.detached(priority: .utility) { [weak self] in
            for await write in stream {
                await Self.perform(write, store: store, rules: rules, recorder: self)
            }
        }
        // A session left open by a force-quit closes first, before any new checkpoint.
        writes.yield(.recover)
        guard observeApp else { return }
        let center = NotificationCenter.default
        observers.append(center.addMainActorObserver(forName: UIApplication.didEnterBackgroundNotification) { [weak self] in
            self?.appDidEnterBackground()
        })
        observers.append(center.addMainActorObserver(forName: UIApplication.willEnterForegroundNotification) { [weak self] in
            self?.appWillEnterForeground()
        })
    }

    deinit {
        writes.finish()
    }

    // MARK: - Events (main thread, cheap)

    func readerOpened(fingerprintKey: String, hasRealPages: Bool) {
        let time = now()
        apply(machine.open(ReadingSessionBook(fingerprintKey: fingerprintKey, hasRealPages: hasRealPages), now: time))
        writes.yield(.bookOpened(fingerprintKey, today: ReadingStatusDate.string(from: time)))
    }

    func readerPosition(totalProgression: Double?, page: Int?) {
        apply(machine.position(totalProgression: totalProgression, page: page, now: now()))
    }

    func readerActivity() {
        apply(machine.activity(now: now()))
    }

    func readAloudChanged(active: Bool) {
        apply(machine.readAloud(active: active, now: now()))
        armIdleTimer()
    }

    /// `fingerprintKey`: only the reader that opened the book may close it (a
    /// reopened reader's late `onDisappear` must not end the new session).
    func readerClosed(fingerprintKey: String) {
        guard machine.book?.fingerprintKey == fingerprintKey else { return }
        apply(machine.close(now: now()))
    }

    func appDidEnterBackground() {
        apply(machine.background(now: now()), background: true)
    }

    func appWillEnterForeground() {
        apply(machine.foreground(now: now()))
    }

    /// Test seam: runs after every write queued so far.
    func flushWrites() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writes.yield(.barrier { continuation.resume() })
        }
    }

    // MARK: - Internals

    private func apply(_ events: [ReadingSessionEvent], background: Bool = false) {
        for event in events {
            switch event {
            case .started(let open):
                lastCheckpoint = open.startedAt
                writes.yield(.checkpoint(open))
                logger.notice("Reading session opened: \(open.id.uuidString.lowercased(), privacy: .public), book \(open.book.fingerprintKey, privacy: .public)")
            case .ended(let open, let closed, let reason):
                lastCheckpoint = nil
                writes.yield(.ended(open, closed, background: background))
                if let closed {
                    logger.notice("Reading session closed (\(reason.rawValue, privacy: .public)): \(open.id.uuidString.lowercased(), privacy: .public), book \(open.book.fingerprintKey, privacy: .public), duration \(closed.durationSeconds, privacy: .public) s, progression \(closed.startProgression, privacy: .public) -> \(closed.endProgression, privacy: .public), pages \(closed.pages.map { String($0) } ?? "server", privacy: .public)")
                } else {
                    logger.notice("Reading session dropped (\(reason.rawValue, privacy: .public)): \(open.id.uuidString.lowercased(), privacy: .public), too short or no position")
                }
            }
        }
        if let open = machine.session, let last = lastCheckpoint,
           open.lastActivity.timeIntervalSince(last) >= checkpointInterval {
            lastCheckpoint = open.lastActivity
            writes.yield(.checkpoint(open))
        }
        if machine.session == nil {
            idleTimer?.cancel()
            idleTimer = nil
        } else {
            armIdleTimer()
        }
    }

    private func armIdleTimer() {
        guard idleTimer == nil, machine.idleDeadline != nil else { return }
        idleTimer = Task { [weak self, sleep] in
            while let deadline = self?.machine.idleDeadline, let now = self?.now() {
                // Sleeps at least a moment, so a deadline that is due but not yet past
                // cannot spin.
                let wait = max(deadline.timeIntervalSince(now), 0.25)
                do { try await sleep(.milliseconds(Int64((wait * 1000).rounded(.up)))) } catch { return }
                guard !Task.isCancelled, let self else { return }
                let events = self.machine.tick(now: self.now())
                if !events.isEmpty {
                    self.idleTimer = nil
                    self.apply(events)
                    return
                }
            }
            self?.idleTimer = nil
        }
    }

    private nonisolated static func perform(
        _ write: Write, store: ReadingStatsStore, rules: ReadingSessionRules, recorder: ReadingSessionRecorder?
    ) async {
        switch write {
        case .recover:
            let machine = ReadingSessionMachine(rules: rules)
            await store.recoverCheckpoint { machine.recover($0) }
        case .checkpoint(let open):
            await store.saveCheckpoint(open)
        case .ended(let open, let closed, let background):
            await store.sessionEnded(open, closed: closed)
            if background, closed != nil {
                await MainActor.run { recorder?.pushInBackground?() }
            }
        case .bookOpened(let key, let today):
            await store.bookOpened(fingerprintKey: key, today: today)
        case .barrier(let done):
            done()
        }
    }
}

extension EnvironmentValues {
    @Entry var readingSessions: ReadingSessionRecorder?
}
