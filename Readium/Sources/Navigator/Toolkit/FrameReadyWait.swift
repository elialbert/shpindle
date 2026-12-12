//
//  Shpindle (task 0179): not part of upstream Readium 3.9.0.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import Foundation
import ReadiumInternal

/// Waits for a page view to report that it drew a frame, for at most a given time.
///
/// `PaginationView` keeps a snapshot over the screen after a non-animated move until the new page
/// has painted (Readium issue 737). Upstream waited a flat 0.1 s; this ends the wait at the
/// page's next frame instead, and the timeout makes sure a web view that never answers cannot
/// keep the snapshot up.
@MainActor
enum FrameReadyWait {
    enum Outcome: Equatable {
        /// The page reported a drawn frame.
        case frame
        /// The time ran out (or the caller was cancelled) first.
        case timedOut
    }

    /// Runs `frame` and returns as soon as it reports `true`, or after `timeout`, whichever comes
    /// first. `frame` returning `false` (the page could not tell) leaves the timeout in charge.
    /// `frame` is cancelled when the wait ends and is not awaited past the return; it should
    /// return promptly on cancellation (see `CancellableCallback`) so it releases what it holds.
    static func run(
        timeout: TimeInterval,
        frame: @escaping @MainActor () async -> Bool
    ) async -> Outcome {
        let gate = Gate()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
                gate.continuation = continuation
                gate.frameTask = Task { @MainActor in
                    if await frame() {
                        gate.finish(.frame)
                    }
                }
                gate.timeoutTask = Task { @MainActor in
                    try? await Task.sleep(seconds: timeout)
                    gate.finish(.timedOut)
                }
            }
        } onCancel: {
            Task { @MainActor in gate.finish(.timedOut) }
        }
    }

    /// Resumes the caller once, from whichever side finishes first.
    @MainActor
    private final class Gate {
        var continuation: CheckedContinuation<Outcome, Never>?
        var frameTask: Task<Void, Never>?
        var timeoutTask: Task<Void, Never>?

        func finish(_ outcome: Outcome) {
            guard let continuation else {
                return
            }
            self.continuation = nil
            frameTask?.cancel()
            timeoutTask?.cancel()
            frameTask = nil
            timeoutTask = nil
            continuation.resume(returning: outcome)
        }
    }
}

/// Turns a completion-handler call into an async value that returns `fallback`
/// as soon as the calling task is cancelled. Exactly one value is returned; a
/// completion that arrives after that (or never) is ignored, and only the
/// small resume box stays with it, not the caller.
@MainActor
enum CancellableCallback {
    static func value<T>(
        default fallback: T,
        _ start: (_ resume: @escaping @MainActor (T) -> Void) -> Void
    ) async -> T {
        let once = Once<T>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<T, Never>) in
                once.continuation = continuation
                if Task.isCancelled {
                    once.resume(fallback)
                    return
                }
                start { [weak once] value in once?.resume(value) }
            }
        } onCancel: {
            Task { @MainActor in once.resume(fallback) }
        }
    }

    @MainActor
    private final class Once<T> {
        var continuation: CheckedContinuation<T, Never>?

        func resume(_ value: T) {
            guard let continuation else {
                return
            }
            self.continuation = nil
            continuation.resume(returning: value)
        }
    }
}
