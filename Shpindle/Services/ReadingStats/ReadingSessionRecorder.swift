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
// - One timer per session: it sleeps until the idle deadline, and if a turn
//   moved the deadline it sleeps the remainder. While read-aloud plays it wakes
//   every `checkpointInterval` to count the narration as activity and
//   checkpoint it, and it wakes at the §24.4 24 h cap to split the session.
//   Clock and sleep are injected, so tests drive it without real waits.
// - Every reader event carries the reader's token: only the reader that opened
//   the current book moves its session (a replaced reader's late event cannot).
// - Every write carries the account signed in when its event happened (read on
//   the main thread from `owner`; a session's, when it started), so a write
//   that lands after a switch goes to its own account, never the next one
//   (§24.1).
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
    private let logger = TailLogger(subsystem: "com.elialbert.shpindle", category: "ReadingSessions")
    private var idleTimer: Task<Void, Never>?
    private var lastCheckpoint: Date?
    private let writes: AsyncStream<Write>.Continuation
    private var writer: Task<Void, Never>?
    private var observers: [any NSObjectProtocol] = []
    /// The reader instance that opened the current book.
    private var readerToken: UUID?
    /// A session closed while the app is in the background: push it before iOS suspends us.
    var pushInBackground: (@MainActor () -> Void)?
    /// The account a write made now belongs to. Unset, writes go to whichever
    /// account is active when they land.
    var owner: (@MainActor () -> ReadingStatsOwner)?

    private enum Write: Sendable {
        case recover
        case checkpoint(OpenReadingSession, ReadingStatsOwner)
        case ended(OpenReadingSession, ClosedReadingSession?, background: Bool, ReadingStatsOwner)
        case bookOpened(String, today: String, ReadingStatsOwner)
        case setStatus(ReadingStatus?, String, today: String, ReadingStatsOwner, onlyFrom: [ReadingStatus?]?, CheckedContinuation<ReadingStatusInfo, Never>)
        case statusInfo(String, CheckedContinuation<ReadingStatusInfo, Never>)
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

    /// `token` identifies the reader instance; a repeated call from the same one is ignored.
    func readerOpened(fingerprintKey: String, hasRealPages: Bool, token: UUID) {
        guard readerToken != token else { return }
        readerToken = token
        let time = now()
        apply(machine.open(ReadingSessionBook(fingerprintKey: fingerprintKey, hasRealPages: hasRealPages), now: time))
        writes.yield(.bookOpened(fingerprintKey, today: ReadingStatusDate.string(from: time), currentOwner))
    }

    func readerPosition(totalProgression: Double?, page: Int?, token: UUID) {
        guard readerToken == token else { return }
        apply(machine.position(totalProgression: totalProgression, page: page, now: now()))
    }

    func readerActivity(token: UUID) {
        guard readerToken == token else { return }
        apply(machine.activity(now: now()))
    }

    func readAloudChanged(active: Bool, token: UUID) {
        guard readerToken == token else { return }
        apply(machine.readAloud(active: active, now: now()))
        restartTimer()
    }

    /// Only the reader that opened the book may close it: a replaced reader's late
    /// `onDisappear` (even for the same book) must not end the new session.
    func readerClosed(token: UUID) {
        guard readerToken == token else { return }
        readerToken = nil
        apply(machine.close(now: now()))
    }

    // MARK: - Reading status (ordered after the first-open write)

    /// The status as the user sees it. Queued behind earlier writes, so it
    /// reflects the first-open `reading`.
    func statusInfo(fingerprintKey: String) async -> ReadingStatusInfo {
        await withCheckedContinuation { continuation in
            if case .terminated = writes.yield(.statusInfo(fingerprintKey, continuation)) {
                continuation.resume(returning: ReadingStatusInfo())
            }
        }
    }

    /// A status the user picked. Queued behind the first-open write, so that
    /// write can never land after (and undo) the user's choice.
    func setStatus(_ status: ReadingStatus?, fingerprintKey: String) async -> ReadingStatusInfo {
        await setStatus(status, fingerprintKey: fingerprintKey, onlyFrom: nil)
    }

    /// Task 0197: the reader reached the end. Finishes a book that has no status,
    /// "want to read" or "reading", and leaves one the user already finished or
    /// gave up on. Queued and synced like a picked status.
    @discardableResult
    func finishAtEnd(fingerprintKey: String) async -> ReadingStatusInfo {
        await setStatus(.finished, fingerprintKey: fingerprintKey, onlyFrom: [nil, .want, .reading])
    }

    private func setStatus(_ status: ReadingStatus?, fingerprintKey: String, onlyFrom: [ReadingStatus?]?) async -> ReadingStatusInfo {
        let today = ReadingStatusDate.string(from: now())
        return await withCheckedContinuation { continuation in
            // A finished stream would never answer: resume rather than hang the caller.
            if case .terminated = writes.yield(.setStatus(status, fingerprintKey, today: today, currentOwner, onlyFrom: onlyFrom, continuation)) {
                continuation.resume(returning: ReadingStatusInfo())
            }
        }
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

    private var currentOwner: ReadingStatsOwner { owner?() ?? .active }
    /// The account the open session started in: its checkpoints and its end go there.
    private var sessionOwner: ReadingStatsOwner = .active

    private func apply(_ events: [ReadingSessionEvent], background: Bool = false) {
        for event in events {
            switch event {
            case .started(let open):
                lastCheckpoint = open.startedAt
                sessionOwner = currentOwner
                writes.yield(.checkpoint(open, sessionOwner))
                logger.notice("Reading session opened: \(open.id.uuidString.lowercased(), privacy: .public), book \(open.book.fingerprintKey, privacy: .public)")
            case .ended(let open, let closed, let reason):
                lastCheckpoint = nil
                writes.yield(.ended(open, closed, background: background, sessionOwner))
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
            writes.yield(.checkpoint(open, sessionOwner))
        }
        if machine.session == nil {
            idleTimer?.cancel()
            idleTimer = nil
        } else {
            armIdleTimer()
        }
    }

    private func restartTimer() {
        idleTimer?.cancel()
        idleTimer = nil
        armIdleTimer()
    }

    /// The next time the timer must look: the idle deadline, the 24 h cap, or
    /// (reading aloud) the next narration heartbeat.
    private func nextWake(now: Date) -> Date? {
        guard let session = machine.session else { return nil }
        var wake = session.startedAt.addingTimeInterval(machine.rules.maximumDuration)
        if let idle = machine.idleDeadline { wake = min(wake, idle) }
        if machine.isReadingAloud { wake = min(wake, now.addingTimeInterval(checkpointInterval)) }
        return wake
    }

    private func armIdleTimer() {
        guard idleTimer == nil, nextWake(now: now()) != nil else { return }
        idleTimer = Task { [weak self, sleep] in
            while let now = self?.now(), let wake = self?.nextWake(now: now) {
                // Sleeps at least a moment, so a deadline that is due but not yet past
                // cannot spin.
                let wait = max(wake.timeIntervalSince(now), 0.25)
                do { try await sleep(.milliseconds(Int64((wait * 1000).rounded(.up)))) } catch { return }
                guard !Task.isCancelled, let self else { return }
                let time = self.now()
                // Narration is reading: it moves the activity time and the checkpoint.
                var events = self.machine.isReadingAloud ? self.machine.activity(now: time) : []
                events += self.machine.tick(now: time)
                if !events.isEmpty || self.machine.isReadingAloud {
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
            await store.installRecovery { machine.recover($0) }
        case .checkpoint(let open, let owner):
            await store.saveCheckpoint(open, owner: owner)
        case .ended(let open, let closed, let background, let owner):
            if !(await store.sessionEnded(open, closed: closed, owner: owner)) {
                TailLogger(subsystem: "com.elialbert.shpindle", category: "ReadingSessions")
                    .error("Reading session \(open.id.uuidString.lowercased(), privacy: .public) not saved yet; kept in memory, the store retries")
            }
            if background, closed != nil {
                await MainActor.run { recorder?.pushInBackground?() }
            }
        case .bookOpened(let key, let today, let owner):
            await store.bookOpened(fingerprintKey: key, today: today, owner: owner)
        case .setStatus(let status, let key, let today, let owner, let onlyFrom, let continuation):
            continuation.resume(returning: await store.setStatus(
                status, fingerprintKey: key, today: today, owner: owner, onlyFrom: onlyFrom))
        case .statusInfo(let key, let continuation):
            continuation.resume(returning: await store.statusInfo(fingerprintKey: key))
        case .barrier(let done):
            done()
        }
    }
}

extension EnvironmentValues {
    @Entry var readingSessions: ReadingSessionRecorder?
}
