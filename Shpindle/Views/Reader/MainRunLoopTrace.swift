#if DEBUG
import Foundation
import QuartzCore

/// Simulator diagnostic. Measures wall time between a main-run-loop wake and
/// its next idle point, including synchronous waits and descheduling.
@MainActor
enum MainRunLoopTrace {
    private static var startedAt: CFTimeInterval?
    private static var segments: [(start: CFTimeInterval, end: CFTimeInterval)] = []
    private static var next = 0
    private static let capacity = 256

    static func start() {
        let activities: CFRunLoopActivity = [.afterWaiting, .beforeWaiting, .exit]
        let observer = CFRunLoopObserverCreateWithHandler(nil, activities.rawValue, true, 0) { _, activity in
            MainActor.assumeIsolated {
                let now = CACurrentMediaTime()
                if activity == .afterWaiting {
                    startedAt = now
                } else if let start = startedAt {
                    startedAt = nil
                    guard now - start >= 0.004 else { return }
                    if segments.count < capacity {
                        segments.append((start, now))
                    } else {
                        segments[next] = (start, now)
                    }
                    next = (next + 1) % capacity
                }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    static func longest(since start: CFTimeInterval) -> Double {
        let now = CACurrentMediaTime()
        var longest = startedAt.map { now - max($0, start) } ?? 0
        for segment in segments where segment.end > start {
            longest = max(longest, segment.end - max(start, segment.start))
        }
        return longest * 1000
    }
}
#endif
