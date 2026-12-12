// Purpose: Timing marks for the book-open path (task 0058): signposts for
// Instruments, and in DEBUG a list the render recorder writes to its log, so a
// UI test can time library tap to correct page.
//
// @coordinates-with: LibraryView.swift, ReadiumEPUBHost+Body.swift,
//   ReaderRenderRecorder.swift

import QuartzCore

@MainActor
enum ReaderOpenTrace {
    static private(set) var performance: ReaderPerformance?
    private static var lastBook: String?

    #if DEBUG
    static private(set) var tappedAt: CFTimeInterval?
    /// Marks made since the tap, in order.
    static private(set) var marks: [(name: String, at: CFTimeInterval)] = []
    static var onMark: ((String, CFTimeInterval) -> Void)?
    #endif

    /// The library tap.
    static func begin(book: LibraryBookItem) {
        performance?.finish(completed: false)
        ReaderPerformance.bookBytes = book.fileByteCount
        ReaderPerformance.chapters = nil
        let operation: ReaderPerformance.Operation = lastBook.map {
            $0 == book.fingerprintKey ? .openSame : .openDifferent
        } ?? .openCold
        lastBook = book.fingerprintKey
        let trace = ReaderPerformance(operation)
        if operation == .openCold {
            trace.metric("appInitToLibrary", ms: ReaderPerformance.libraryReadyMs)
            trace.metric("libraryMainCPU", ms: ReaderPerformance.libraryMainCPUMs)
        }
        performance = trace
        #if DEBUG
        if ReaderPerformance.isBenchmarking {
            _ = ReaderPerformance.readiumOpenObserver
            _ = ReaderPerformance.readiumNeighbourObserver
        }
        tappedAt = CACurrentMediaTime()
        marks = []
        #endif
    }

    static func mark(_ name: StaticString) {
        performance?.mark(name)
        #if DEBUG
        let now = CACurrentMediaTime()
        marks.append((String(describing: name), now))
        onMark?(String(describing: name), now)
        #endif
    }

    /// The saved page is on screen.
    static func end(completed: Bool = true) {
        performance?.finish(completed: completed)
        performance = nil
    }
}
