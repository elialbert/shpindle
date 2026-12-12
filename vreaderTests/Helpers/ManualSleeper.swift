// Purpose: A debounce sleep that only finishes when the test says so (task 0167).
// Inject `sleeper.sleep` where production takes a `DebounceSleep`; the test then
// drives the debounce with `fireAll()` instead of waiting on the wall clock, so a
// starved main actor can't make it flake.
//
// - `waitUntilSleeping(count:)` waits (without sleeping) until that many sleeps
//   are pending, i.e. the debouncer has armed.
// - `fireAll()` finishes every pending sleep normally.
// - A sleeping task that is cancelled throws `CancellationError`, like Task.sleep.
//
// @coordinates-with DebounceSleep.swift

import Foundation
@testable import vreader

actor ManualSleeper {
    private var pending: [Int: CheckedContinuation<Void, Error>] = [:]
    private var cancelledBeforeArming: Set<Int> = []
    private var nextID = 0
    private var arrivalWaiters: [(isReady: @Sendable (Int, Int) -> Bool, continuation: CheckedContinuation<Void, Never>)] = []

    /// Durations requested so far, in order. Lets a test assert the interval.
    private(set) var requested: [Duration] = []
    /// Sleeps that ended by cancellation (a reset debounce, a cancel).
    private(set) var cancelledCount = 0

    nonisolated var sleep: DebounceSleep {
        { duration in try await self.suspend(for: duration) }
    }

    var pendingCount: Int { pending.count }

    private func suspend(for duration: Duration) async throws {
        let id = nextID
        nextID += 1
        requested.append(duration)
        wakeWaiters()
        try await withTaskCancellationHandler(
            operation: { try await self.arm(id) },
            onCancel: { Task { await self.cancel(id) } })
        // Like Task.sleep: a task cancelled while it slept doesn't return normally.
        try Task.checkCancellation()
    }

    private func arm(_ id: Int) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            if cancelledBeforeArming.remove(id) != nil || Task.isCancelled {
                cancelledCount += 1
                continuation.resume(throwing: CancellationError())
                return
            }
            pending[id] = continuation
            wakeWaiters()
        }
    }

    private func cancel(_ id: Int) {
        if let continuation = pending.removeValue(forKey: id) {
            cancelledCount += 1
            continuation.resume(throwing: CancellationError())
        } else {
            cancelledBeforeArming.insert(id)
        }
    }

    private func wakeWaiters() {
        let (pendingNow, requestedNow) = (pending.count, requested.count)
        let ready = arrivalWaiters.filter { $0.isReady(pendingNow, requestedNow) }
        arrivalWaiters.removeAll { $0.isReady(pendingNow, requestedNow) }
        for waiter in ready { waiter.continuation.resume() }
    }

    /// Returns once `count` sleeps are pending.
    func waitUntilSleeping(count: Int = 1) async {
        if pending.count >= count { return }
        await withCheckedContinuation { arrivalWaiters.append(({ pending, _ in pending >= count }, $0)) }
    }

    /// Returns once `count` sleeps have been requested in total (armed or already
    /// cancelled). Use it after a burst of changes, so no earlier sleep is
    /// mistaken for the last one.
    func waitUntilRequested(count: Int) async {
        if requested.count >= count { return }
        await withCheckedContinuation { arrivalWaiters.append(({ _, requested in requested >= count }, $0)) }
    }

    /// Finishes every pending sleep, as if its duration had elapsed.
    func fireAll() {
        let all = pending
        pending = [:]
        for (_, continuation) in all { continuation.resume() }
    }
}
