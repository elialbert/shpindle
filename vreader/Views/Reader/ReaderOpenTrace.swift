// Purpose: Timing marks for the book-open path (task 0058): signposts for
// Instruments, and in DEBUG a list the render recorder writes to its log, so a
// UI test can time library tap to correct page.
//
// @coordinates-with: LibraryView.swift, ReadiumEPUBHost+Body.swift,
//   ReaderRenderRecorder.swift

import OSLog
import QuartzCore

@MainActor
enum ReaderOpenTrace {
    private static let signposter = OSSignposter(subsystem: "com.vreader.app", category: "BookOpen")
    private static var interval: OSSignpostIntervalState?

    #if DEBUG
    static private(set) var tappedAt: CFTimeInterval?
    /// Marks made since the tap, in order.
    static private(set) var marks: [(name: String, at: CFTimeInterval)] = []
    static var onMark: ((String, CFTimeInterval) -> Void)?
    #endif

    /// The library tap.
    static func begin() {
        if let interval { signposter.endInterval("open", interval) }
        interval = signposter.beginInterval("open")
        #if DEBUG
        tappedAt = CACurrentMediaTime()
        marks = []
        #endif
    }

    static func mark(_ name: StaticString) {
        signposter.emitEvent("openStep", "\(String(describing: name), privacy: .public)")
        #if DEBUG
        let now = CACurrentMediaTime()
        marks.append((String(describing: name), now))
        onMark?(String(describing: name), now)
        #endif
    }

    /// The saved page is on screen.
    static func end() {
        if let interval { signposter.endInterval("open", interval) }
        interval = nil
    }
}
