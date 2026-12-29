// Purpose: Task 0254 — notices a blocked main thread from a background timer: it posts an
// empty block to the main queue and reports when the main thread has not answered for
// `threshold`, and again when it finally does. No stacks are captured.
//
// Key decisions:
// - One timer on its own queue; at most one ping outstanding.
// - Time is counted from the last answer, not from the ping, so a block that began between
//   two pings is not cut short. No block over `threshold` is missed; one up to `interval`
//   shorter may be reported.
// - Both callbacks run on the watchdog's queue, so "start" is always written before "end".
// - A gap between ticks means the process was suspended (or the timer starved): the
//   outstanding ping is forgotten, so time asleep is never counted as a hang. The clock is
//   uptime, which stops while the device sleeps.
//
// @coordinates-with: DiagnosticsTail.swift

import Foundation
import os

final class MainThreadWatchdog: Sendable {
    private struct State {
        var timer: (any DispatchSourceTimer)?
        /// Bumped on start and stop, so a ping from before is ignored.
        var generation = 0
        var pinging = false
        var reported = false
        var lastAnswer: UInt64 = 0
        var lastTick: UInt64 = 0
    }

    private let threshold: TimeInterval
    private let interval: TimeInterval
    private let onStart: @Sendable () -> Void
    private let onEnd: @Sendable (_ milliseconds: Int) -> Void
    private let clock: @Sendable () -> UInt64
    private let ping: @Sendable (@escaping @Sendable () -> Void) -> Void
    private let queue = DispatchQueue(label: "com.elialbert.shpindle.watchdog", qos: .utility)
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    /// `clock` (nanoseconds) and `ping` (runs a block on the watched thread) are for tests.
    init(threshold: TimeInterval = 2, interval: TimeInterval = 0.25,
         clock: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds },
         ping: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
         onStart: @escaping @Sendable () -> Void,
         onEnd: @escaping @Sendable (Int) -> Void) {
        self.threshold = threshold
        self.interval = interval
        self.clock = clock
        self.ping = ping
        self.onStart = onStart
        self.onEnd = onEnd
    }

    /// The production watchdog: its lines go straight to `tail`.
    convenience init(tail: DiagnosticsTail) {
        self.init(onStart: { tail.appendDirect("main-hang start") },
                  onEnd: { tail.appendDirect("main-hang end ms=\($0)") })
    }

    deinit {
        state.withLockUnchecked { $0.timer?.cancel() }
    }

    func start() {
        let now = clock()
        state.withLockUnchecked { state in
            guard state.timer == nil else { return }
            state.generation += 1
            state.pinging = false
            state.lastAnswer = now
            state.lastTick = now
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(50))
            timer.setEventHandler { [weak self] in self?.tick() }
            state.timer = timer
            timer.resume()
        }
    }

    func stop() {
        state.withLockUnchecked { state in
            state.generation += 1
            state.pinging = false
            state.timer?.cancel()
            state.timer = nil
        }
    }

    /// Returns once queued ticks and answers have run (tests).
    func drain() { queue.sync {} }

    private enum Action { case nothing, ping(Int), report }

    /// The timer's work. Internal so tests can drive it with their own clock.
    func tick() {
        let now = clock()
        let action: Action = state.withLockUnchecked { state in
            let gap = Self.seconds(from: state.lastTick, to: now)
            state.lastTick = now
            if gap > interval + threshold {
                state.pinging = false
                state.lastAnswer = now
            }
            guard state.pinging else {
                state.pinging = true
                state.reported = false
                return .ping(state.generation)
            }
            guard !state.reported, Self.seconds(from: state.lastAnswer, to: now) >= threshold else { return .nothing }
            state.reported = true
            return .report
        }
        switch action {
        case .nothing: break
        case .report: onStart()
        case .ping(let generation):
            ping { [weak self] in
                guard let self else { return }
                let at = clock()
                queue.async { self.answered(generation, at: at) }
            }
        }
    }

    private func answered(_ generation: Int, at: UInt64) {
        let hang: (start: Bool, milliseconds: Int)? = state.withLockUnchecked { state in
            guard state.generation == generation, state.pinging else { return nil }
            let blocked = Self.seconds(from: state.lastAnswer, to: at)
            // No tick for that long: the process was suspended, not the main thread blocked.
            let suspended = Self.seconds(from: state.lastTick, to: at) > interval + threshold
            state.pinging = false
            state.lastAnswer = at
            guard state.reported || (!suspended && blocked >= threshold) else { return nil }
            return (!state.reported, Int(blocked * 1000))
        }
        guard let hang else { return }
        if hang.start { onStart() }
        onEnd(hang.milliseconds)
    }

    private static func seconds(from: UInt64, to: UInt64) -> TimeInterval {
        to > from ? TimeInterval(to - from) / 1e9 : 0
    }
}
