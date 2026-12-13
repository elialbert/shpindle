//
//  Shpindle (task 0192): not part of upstream Readium 3.9.0.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import Foundation

/// A set of suspended callers (`go(to:)`, `waitUntilShown()`) that a spread releases when it
/// loads, shows, fails or is cleared, and that each leave on their own when their task is
/// cancelled (a turn that timed out or was cancelled). A cancelled waiter is removed and
/// resumed exactly once; the spread and its load carry on for the other waiters.
///
/// All state lives on the main actor. `onCancel` can run on any thread, so it hops to the main
/// actor; each waiter has an id so a late hop never touches a newer waiter, and a task that is
/// cancelled before it registers returns without registering.
@_spi(ShpindleTesting)
@MainActor
public final class CancellableWaiters<Value: Sendable> {
    private var waiters: [UInt64: CheckedContinuation<Value, Never>] = [:]
    private var nextID: UInt64 = 0

    public init() {}

    /// Callers currently suspended in `wait(cancelledValue:)`.
    public var count: Int { waiters.count }

    /// Suspends until `resumeAll(_:)`, or until the calling task is cancelled, which returns
    /// `cancelledValue`.
    public func wait(cancelledValue: Value) async -> Value {
        nextID += 1
        let id = nextID
        if WaiterShield.isShielded {
            return await withCheckedContinuation { waiters[id] = $0 }
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Value, Never>) in
                if Task.isCancelled {
                    continuation.resume(returning: cancelledValue)
                    return
                }
                waiters[id] = continuation
            }
        } onCancel: { [weak self] in
            Task { @MainActor in
                self?.waiters.removeValue(forKey: id)?.resume(returning: cancelledValue)
            }
        }
    }

    /// Resumes every waiter with `value`; later cancellations find nothing to resume.
    public func resumeAll(_ value: Value) {
        let current = waiters
        waiters = [:]
        for continuation in current.values {
            continuation.resume(returning: value)
        }
    }
}

/// Shpindle 0192: lets a caller opt out of cancellation for the waits it makes inside
/// `ignoringCancellation(_:)` (preload loops, which `PaginationView` replaces or cancels on a
/// window change while their spread keeps loading and must still be waited for). Only a
/// task-local is read; no extra task hop is added to the wait.
@_spi(ShpindleTesting)
public enum WaiterShield {
    @TaskLocal static var isShielded = false

    @MainActor
    public static func ignoringCancellation<T>(_ operation: @MainActor () async -> T) async -> T {
        await $isShielded.withValue(true) { await operation() }
    }
}
