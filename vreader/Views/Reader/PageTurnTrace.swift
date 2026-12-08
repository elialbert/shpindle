// Purpose: Task 0057 — timing of the page-turn path. Signposts for Instruments
// in every build; in DEBUG, with `VREADER_TURN_LOG=<path>` set, one JSON line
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
//   vreaderUITests/Reader/PageTurnBenchmarkTests.swift

#if canImport(UIKit)
import Foundation
import os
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

    private static let signposter = OSSignposter(subsystem: "com.vreader.app", category: "PageTurn")
    private static var interval: OSSignpostIntervalState?

    static func begin() {
        if let interval { signposter.endInterval("turn", interval) }
        interval = signposter.beginInterval("turn")
        #if DEBUG
        Log.begin()
        #endif
    }

    static func mark(_ stage: Stage) {
        signposter.emitEvent("stage", "\(stage.rawValue, privacy: .public)")
        if stage == .settled, let current = interval {
            signposter.endInterval("turn", current)
            interval = nil
        }
        #if DEBUG
        Log.mark(stage)
        #endif
    }

    /// Records the finger lifting, to time Readium's delivery of the tap.
    static func observeTouches(in view: UIView) {
        #if DEBUG
        guard Log.url != nil else { return }
        view.addGestureRecognizer(TouchUpObserver())
        #endif
    }

    #if DEBUG
    @MainActor
    private enum Log {
        static let url = ProcessInfo.processInfo.environment["VREADER_TURN_LOG"]
            .map { URL(fileURLWithPath: $0) }
        static let tail: Duration = .milliseconds(600)

        static var lastTouchUp: CFTimeInterval = 0
        private static var start: CFTimeInterval = 0
        private static var startCPU: UInt64 = 0
        private static var line: [String: Double] = [:]
        private static var flush: Task<Void, Never>?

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

    /// Sees every touch end under its view and never recognizes anything.
    private final class TouchUpObserver: UIGestureRecognizer {
        init() {
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            Log.lastTouchUp = touches.first?.timestamp ?? CACurrentMediaTime()
            state = .failed
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            state = .failed
        }
    }
    #endif
}
#endif
