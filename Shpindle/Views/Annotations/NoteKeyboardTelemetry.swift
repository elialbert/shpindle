// Purpose: Task 0240 — a NOTICE log line when a note editor gains or loses focus and when
// the keyboard shows or hides while a reader is open, so a focus/keyboard loop (0240: the
// highlight card's note field lost focus every time the keyboard squeezed it) is visible in
// a phone's diagnostics. Rate-limited per event: the first of a burst is logged at once, the
// rest are counted and reported with the next one after the window, so a loop reads as a
// count instead of a flood.
//
// @coordinates-with: NoteFieldAutoFocus.swift, ReaderContainerView.swift,
//   AnnotationThreadSheet.swift

import Foundation
import OSLog
import UIKit

/// Folds repeats of the same event inside `window` into one count. Pure: the caller passes
/// the time, so tests drive it without a clock.
struct NoteKeyboardEventLimiter {
    let window: TimeInterval
    private var bursts: [String: (start: TimeInterval, suppressed: Int)] = [:]

    init(window: TimeInterval = 5) { self.window = window }

    /// What to log for `event` at `now`: `nil` while inside the event's window (counted), else
    /// the count to report, i.e. this event plus every one suppressed since the last line.
    mutating func record(_ event: String, at now: TimeInterval) -> Int? {
        if let burst = bursts[event], now - burst.start < window {
            bursts[event] = (burst.start, burst.suppressed + 1)
            return nil
        }
        let count = (bursts[event]?.suppressed ?? 0) + 1
        bursts[event] = (now, 0)
        return count
    }
}

@MainActor
enum NoteKeyboardTelemetry {
    private static let logger = TailLogger(subsystem: "com.elialbert.shpindle", category: "NoteKeyboard")
    private static var limiter = NoteKeyboardEventLimiter()
    private static var openReaders = 0
    private static var observers: [NSObjectProtocol] = []

    /// A note field (`editor` names which: card, addNote, pdfNote, threadReply) gained or lost focus.
    static func noteFocus(_ focused: Bool, editor: String) {
        log("focus \(focused ? "gained" : "lost") editor=\(editor)")
    }

    /// The reader opened: keyboard show/hide is logged until the last one closes.
    static func readerAppeared() {
        openReaders += 1
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers = [
            center.addMainActorObserver(forName: UIResponder.keyboardDidShowNotification) {
                log("keyboard shown")
            },
            center.addMainActorObserver(forName: UIResponder.keyboardDidHideNotification) {
                log("keyboard hidden")
            },
        ]
    }

    static func readerDisappeared() {
        openReaders = max(0, openReaders - 1)
        guard openReaders == 0 else { return }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    private static func log(_ event: String) {
        guard let count = limiter.record(event, at: ProcessInfo.processInfo.systemUptime) else { return }
        if count == 1 {
            logger.notice("noteKeyboard \(event, privacy: .public)")
        } else {
            // `folded`: how many of this event were counted, not logged, since its last line
            // (a loop shows here as a steady count every window).
            logger.notice("noteKeyboard \(event, privacy: .public) folded=\(count - 1, privacy: .public)")
        }
    }
}
