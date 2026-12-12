// Purpose: Task 92 (PR #101 review P2-A) — a `beginBackgroundTask` wrapper that
// ends the task exactly once: when the caller's work finishes, or from the
// expiration handler if iOS runs out of background time first. Without an
// expiration handler, a task still running at expiry gets the app killed, and the
// Shpindex push flush now waits on the network inside these tasks.

import UIKit

@MainActor
final class BackgroundTaskGuard {
    typealias Begin = @MainActor (String, @escaping @MainActor @Sendable () -> Void) -> UIBackgroundTaskIdentifier
    typealias End = @MainActor (UIBackgroundTaskIdentifier) -> Void

    private var id: UIBackgroundTaskIdentifier = .invalid
    private let endTask: End

    init(
        name: String,
        begin: Begin = { name, handler in
            UIApplication.shared.beginBackgroundTask(withName: name, expirationHandler: handler)
        },
        end: @escaping End = { UIApplication.shared.endBackgroundTask($0) }
    ) {
        self.endTask = end
        // The handler holds the guard strongly; UIKit drops the handler once the
        // task ends, so there is no lasting cycle.
        id = begin(name) { [self] in
            MainActor.assumeIsolated { self.end() }
        }
    }

    /// Ends the task. Safe to call more than once and after expiry.
    func end() {
        guard id != .invalid else { return }
        let ending = id
        id = .invalid
        endTask(ending)
    }
}
