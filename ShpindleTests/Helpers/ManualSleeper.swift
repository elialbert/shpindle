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
import Testing
@testable import Shpindle

actor ManualSleeper {
    private var pending: [Int: CheckedContinuation<Void, Error>] = [:]
    private var cancelledBeforeArming: Set<Int> = []
    private var nextID = 0
    private var nextWaiterID = 0
    private var arrivalWaiters: [Int: (isReady: @Sendable (Int, Int) -> Bool,
                                       continuation: CheckedContinuation<Bool, Never>,
                                       timeout: Task<Void, Never>)] = [:]
    private let arrivalTimeout: Duration = .seconds(20)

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
        for (id, waiter) in arrivalWaiters where waiter.isReady(pendingNow, requestedNow) {
            finishWaiter(id, arrived: true)
        }
    }

    private func finishWaiter(_ id: Int, arrived: Bool) {
        guard let waiter = arrivalWaiters.removeValue(forKey: id) else { return }
        waiter.timeout.cancel()
        waiter.continuation.resume(returning: arrived)
    }

    /// Waits for `isReady`, but never forever: a test whose debouncer regressed
    /// fails after `arrivalTimeout` (or when its task is cancelled) instead of
    /// hanging until the watchdog.
    private func waitForArrival(_ what: String, _ isReady: @escaping @Sendable (Int, Int) -> Bool) async {
        if isReady(pending.count, requested.count) { return }
        let id = nextWaiterID
        nextWaiterID += 1
        let arrived = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                if Task.isCancelled { continuation.resume(returning: false); return }
                let timeout = Task { [arrivalTimeout] in
                    try? await Task.sleep(for: arrivalTimeout)
                    await self.finishWaiter(id, arrived: false)
                }
                arrivalWaiters[id] = (isReady, continuation, timeout)
            }
        } onCancel: {
            Task { await self.finishWaiter(id, arrived: false) }
        }
        if !arrived && !Task.isCancelled {
            Issue.record("ManualSleeper: timed out waiting for \(what)")
        }
    }

    /// Returns once `count` sleeps are pending (records an issue on timeout).
    func waitUntilSleeping(count: Int = 1) async {
        await waitForArrival("\(count) pending sleep(s)") { pending, _ in pending >= count }
    }

    /// Returns once `count` sleeps have been requested in total (armed or already
    /// cancelled). Use it after a burst of changes, so no earlier sleep is
    /// mistaken for the last one. Records an issue on timeout.
    func waitUntilRequested(count: Int) async {
        await waitForArrival("\(count) requested sleep(s)") { _, requested in requested >= count }
    }

    /// Finishes every pending sleep, as if its duration had elapsed.
    func fireAll() {
        let all = pending
        pending = [:]
        for (_, continuation) in all { continuation.resume() }
    }
}
