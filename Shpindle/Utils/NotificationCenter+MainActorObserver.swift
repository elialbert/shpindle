import Foundation

extension NotificationCenter {
    /// Observes `name` and runs `handler` on the main actor, without ever making
    /// the poster wait for the main thread (task 0163).
    ///
    /// `addObserver(forName:object:queue: .main)` blocks a poster on another
    /// thread until the main queue has run the block. Any defaults write or save
    /// off the main thread then waits for the main thread, and deadlocks when the
    /// main thread is itself waiting on that thread's pool (seen in parallel unit
    /// tests: AVSpeechSynthesisVoice's forced sync on main while every cooperative
    /// thread sat in such a post). Here a post on the main thread still runs the
    /// handler before `post` returns; a post elsewhere schedules it on main.
    func addMainActorObserver(
        forName name: Notification.Name, object: Any? = nil,
        handler: @escaping @MainActor @Sendable () -> Void
    ) -> NSObjectProtocol {
        addObserver(forName: name, object: object, queue: nil) { _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { handler() }
            } else {
                DispatchQueue.main.async { handler() }
            }
        }
    }
}
