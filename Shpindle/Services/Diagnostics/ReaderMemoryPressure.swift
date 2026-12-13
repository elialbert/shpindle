// Purpose: Task 0205. What the app gives back when iOS warns that memory is
// short, before jetsam picks a process to kill: the idle EPUB web views (and
// their WebContent processes), the cached tables of contents and the shared
// URL cache. The warning is recorded as a memory mark first, so diagnostics
// show the footprint that drew it.
//
// Key decisions:
// - The library's web-view refill stays off for `refillHoldoff` after a
//   warning: refilling would start two WebContent processes straight back up.
// - Observed with `addMainActorObserver` (AGENTS.md), never `queue: .main`.
//
// @coordinates-with: ReaderMemoryMarks.swift, ReaderWebViewPrewarm.swift,
//   ShpindleApp.swift, Readium EPUBWebViewPool.swift

import Foundation
import QuartzCore
import ReadiumNavigator
import UIKit

@MainActor
final class ReaderMemoryPressure {
    static let shared = ReaderMemoryPressure()

    /// No pool refill this soon after a warning.
    static let refillHoldoff: CFTimeInterval = 60

    private(set) var lastWarningAt: CFTimeInterval?
    private var observer: NSObjectProtocol?
    private let now: () -> CFTimeInterval

    init(now: @escaping () -> CFTimeInterval = CACurrentMediaTime) {
        self.now = now
    }

    /// Starts listening (idempotent).
    func start(center: NotificationCenter = .default) {
        guard observer == nil else { return }
        observer = center.addMainActorObserver(forName: UIApplication.didReceiveMemoryWarningNotification) { [weak self] in
            self?.handleMemoryWarning()
        }
    }

    func stop(center: NotificationCenter = .default) {
        if let observer { center.removeObserver(observer) }
        observer = nil
    }

    func handleMemoryWarning() {
        lastWarningAt = now()
        ReaderMemoryMarks.record(.memoryWarning)
        EPUBWebViewPool.drain()
        ReaderTOCFactory.dropCachedContents()
        URLCache.shared.removeAllCachedResponses()
    }

    #if DEBUG
    /// Tests that post a warning themselves must not hold off another suite's refill.
    func forgetWarning() { lastWarningAt = nil }
    #endif

    /// Whether a pool refill may start the idle web views now.
    var allowsPoolRefill: Bool {
        guard let lastWarningAt else { return true }
        return now() - lastWarningAt >= Self.refillHoldoff
    }
}
