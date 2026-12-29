// Purpose: Task 0254 — notices a blocked main thread from a background timer: it posts an
// empty block to the main queue and reports when that block has not run within `threshold`,
// and again when it finally does. No stacks are captured.
//
// Key decisions:
// - One timer on its own queue; at most one ping outstanding.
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
        var sentAt: UInt64?
        var reported = false
        var lastTick: UInt64 = 0
    }

    private let threshold: TimeInterval
    private let interval: TimeInterval
    private let onStart: @Sendable () -> Void
    private let onEnd: @Sendable (_ milliseconds: Int) -> Void
    private let queue = DispatchQueue(label: "com.elialbert.shpindle.watchdog", qos: .utility)
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    init(threshold: TimeInterval = 2, interval: TimeInterval = 0.5,
         onStart: @escaping @Sendable () -> Void,
         onEnd: @escaping @Sendable (Int) -> Void) {
        self.threshold = threshold
        self.interval = interval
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
        state.withLockUnchecked { state in
            guard state.timer == nil else { return }
            state.generation += 1
            state.sentAt = nil
            state.lastTick = DispatchTime.now().uptimeNanoseconds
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
            state.sentAt = nil
            state.timer?.cancel()
            state.timer = nil
        }
    }

    private enum Action { case nothing, ping(Int), report }

    private func tick() {
        let now = DispatchTime.now().uptimeNanoseconds
        let action: Action = state.withLockUnchecked { state in
            let gap = Self.seconds(from: state.lastTick, to: now)
            state.lastTick = now
            if gap > interval + threshold { state.sentAt = nil }
            guard let sentAt = state.sentAt else {
                state.sentAt = now
                state.reported = false
                return .ping(state.generation)
            }
            guard !state.reported, Self.seconds(from: sentAt, to: now) >= threshold else { return .nothing }
            state.reported = true
            return .report
        }
        switch action {
        case .nothing: break
        case .report: onStart()
        case .ping(let generation):
            DispatchQueue.main.async { [weak self] in self?.answered(generation) }
        }
    }

    private func answered(_ generation: Int) {
        let now = DispatchTime.now().uptimeNanoseconds
        let hung: Int? = state.withLockUnchecked { state in
            guard state.generation == generation, let sentAt = state.sentAt else { return nil }
            state.sentAt = nil
            return state.reported ? Int(Self.seconds(from: sentAt, to: now) * 1000) : nil
        }
        if let hung { onEnd(hung) }
    }

    private static func seconds(from: UInt64, to: UInt64) -> TimeInterval {
        to > from ? TimeInterval(to - from) / 1e9 : 0
    }
}
