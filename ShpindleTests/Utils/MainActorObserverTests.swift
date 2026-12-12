// Task 0163: an observer that runs on the main actor must not make a poster on
// another thread wait for the main thread. With `queue: .main`, Foundation blocks
// the poster until the main queue has run the block. When the main thread is
// itself waiting (here, as in the parallel unit-test deadlock, on other threads),
// that wait never ends.

import Foundation
import os
import Testing
@testable import Shpindle

// Waits are on the handler's own event; the time limit only stops a hang.
@Suite("Main-actor notification observer (task 0163)", .timeLimit(.minutes(1)))
struct MainActorObserverTests {

    private struct Counter: Sendable {
        private let value = OSAllocatedUnfairLock(initialState: 0)
        func bump() { value.withLock { $0 += 1 } }
        var count: Int { value.withLock { $0 } }
    }

    @Test func postFromAnotherThreadDoesNotWaitForTheMainThread() async {
        let center = NotificationCenter()
        let name = Notification.Name("MainActorObserverTests.\(UUID().uuidString)")
        let ran = Counter()
        let (handled, handledOnce) = AsyncStream.makeStream(of: Void.self)
        let token = center.addMainActorObserver(forName: name) { ran.bump(); handledOnce.yield() }
        defer { center.removeObserver(token) }

        let posted = DispatchSemaphore(value: 0)
        // The main thread waits for the post to return, the way a framework call
        // that forces async work to finish synchronously does. Bounded, so the
        // old behaviour fails the test instead of hanging it.
        let returnedInTime = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            DispatchQueue.main.async {
                DispatchQueue.global().async {
                    center.post(name: name, object: nil)
                    posted.signal()
                }
                done.resume(returning: posted.wait(timeout: .now() + 10) == .success)
            }
        }
        #expect(returnedInTime)
        // The handler still runs, on the main actor, once the main thread is free.
        for await _ in handled { break }
        #expect(ran.count == 1)
    }

    @MainActor @Test func postOnTheMainThreadRunsTheHandlerBeforeReturning() {
        let center = NotificationCenter()
        let name = Notification.Name("MainActorObserverTests.\(UUID().uuidString)")
        var ran = 0
        let token = center.addMainActorObserver(forName: name) { ran += 1 }
        defer { center.removeObserver(token) }
        center.post(name: name, object: nil)
        #expect(ran == 1)
    }

    @Test func handlerRunsOnTheMainThread() async {
        let center = NotificationCenter()
        let name = Notification.Name("MainActorObserverTests.\(UUID().uuidString)")
        let onMain = Counter()
        let (handled, handledOnce) = AsyncStream.makeStream(of: Void.self)
        let token = center.addMainActorObserver(forName: name) {
            if Thread.isMainThread { onMain.bump() }
            handledOnce.yield()
        }
        defer { center.removeObserver(token) }
        await Task.detached { center.post(name: name, object: nil) }.value
        for await _ in handled { break }
        #expect(onMain.count == 1)
    }
}
