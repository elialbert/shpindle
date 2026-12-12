// Purpose: Task 0057 — timing of the page-turn path. In DEBUG, with `SHPINDLE_TURN_LOG=<path>` set, one JSON line
// per turn for the simulator benchmark.
//
// Key decisions:
// - Times are milliseconds from the moment the page-turn driver received the
//   turn. `touch` is how long before that the finger lifted.
// - `mainCPU` is the main thread's CPU time from the turn request until the
//   work that follows a turn (location change, probes, SwiftUI updates) has
//   had `tail` to finish.
// - Kept apart from `ReaderRenderRecorder`, whose per-frame probes would
//   dominate what is measured here.
//
// @coordinates-with: PageTurnDriver.swift, ReadiumEPUBHost+Navigation.swift,
//   ShpindleUITests/Reader/PageTurnBenchmarkTests.swift

#if canImport(UIKit)
import Foundation
import QuartzCore
import UIKit

@MainActor
enum PageTurnTrace {

    enum Stage: String {
        /// The old page's snapshot covers the reader.
        case snapshot
        /// Readium's `goForward` / `goBackward` returned.
        case navigated
        /// The ink layer knows which page is on screen.
        case probed
        /// The new page starts to slide in.
        case revealed
        /// The slide finished.
        case settled
    }

    static func begin() {
        #if DEBUG
        Log.begin()
        #endif
    }

    static func mark(_ stage: Stage) {
        #if DEBUG
        Log.mark(stage)
        #endif
    }

    /// Records the finger lifting, to time Readium's delivery of the tap.
    static func observeTouches(in view: UIView) {
        view.addGestureRecognizer(TouchUpObserver())
    }

    #if DEBUG
    static var collectsExtras: Bool { Log.collectsExtras }

    static func addExtra(_ key: String, _ value: Double = 1) {
        Log.addExtra(key, value)
    }

    @MainActor
    private enum Log {
        static let url = ProcessInfo.processInfo.environment["SHPINDLE_TURN_LOG"]
            .map { URL(fileURLWithPath: $0) }
        static let tail: Duration = .milliseconds(600)

        static var lastTouchUp: CFTimeInterval = 0
        private static var start: CFTimeInterval = 0
        private static var startCPU: UInt64 = 0
        private static var line: [String: Double] = [:]
        private static var flush: Task<Void, Never>?

        static var collectsExtras: Bool { url != nil && start > 0 }

        static func addExtra(_ key: String, _ value: Double) {
            guard collectsExtras else { return }
            line[key, default: 0] += value
        }

        static func begin() {
            guard url != nil else { return }
            flush?.cancel()
            write()
            start = CACurrentMediaTime()
            startCPU = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            line = [:]
            let sinceTouch = (start - lastTouchUp) * 1000
            if sinceTouch < 1000 { line["touch"] = sinceTouch }
            lastTouchUp = 0
        }

        static func mark(_ stage: Stage) {
            guard url != nil, start > 0 else { return }
            line[stage.rawValue] = (CACurrentMediaTime() - start) * 1000
            guard stage == .settled else { return }
            flush = Task {
                do { try await Task.sleep(for: tail) } catch { return }
                write()
            }
        }

        private static func write() {
            guard let url, line["settled"] != nil else { return }
            line["mainCPU"] = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - startCPU) / 1_000_000
            let finished = line
            line = [:]
            start = 0
            guard var data = try? JSONEncoder().encode(finished) else { return }
            data.append(0x0A)
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: url)
            }
        }
    }

    #endif

    /// Observes UIKit input timestamps without recognizing or delaying gestures.
    private final class TouchUpObserver: UIGestureRecognizer {
        init() {
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            ReaderPerformance.touchDown = touches.first?.timestamp
            ReaderPerformance.touchUp = nil
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            ReaderPerformance.touchUp = touches.first?.timestamp
            #if DEBUG
            Log.lastTouchUp = touches.first?.timestamp ?? CACurrentMediaTime()
            #endif
            state = .failed
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            state = .failed
        }
    }
}
#endif
