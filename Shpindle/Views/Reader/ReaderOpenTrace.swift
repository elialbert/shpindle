// Purpose: Timing marks for the book-open path (task 0058): signposts for
// Instruments, and in DEBUG a list the render recorder writes to its log, so a
// UI test can time library tap to correct page.
//
// @coordinates-with: LibraryView.swift, ReadiumEPUBHost+Body.swift,
//   ReaderRenderRecorder.swift

import QuartzCore
import ReadiumNavigator

@MainActor
enum ReaderOpenTrace {
    static private(set) var performance: ReaderPerformance?
    private static var lastBook: String?
    /// Task 0195: `EPUBWebViewPool.takenCount` at the tap.
    private static var pooledTakenAtTap: Int?
    /// Task 0208: the launch a restore belongs to, for the pool timings at its end.
    private static var restoreLaunch: CFTimeInterval?

    #if DEBUG
    static private(set) var tappedAt: CFTimeInterval?
    /// Marks made since the tap, in order.
    static private(set) var marks: [(name: String, at: CFTimeInterval)] = []
    static var onMark: ((String, CFTimeInterval) -> Void)?
    #endif

    /// The library tap, or (task 0205, `restoring`) the launch reopening the
    /// book that was open when the app died.
    static func begin(book: LibraryBookItem, restoring: Bool = false) {
        // A superseded open keeps its pooled-view count (review of PR #197).
        end(completed: false)
        ReaderPerformance.bookBytes = book.fileByteCount
        ReaderPerformance.chapters = nil
        let operation: ReaderPerformance.Operation = restoring ? .openRestore : lastBook.map {
            $0 == book.fingerprintKey ? .openSame : .openDifferent
        } ?? .openCold
        lastBook = book.fingerprintKey
        let trace = ReaderPerformance(operation)
        if operation == .openCold {
            trace.metric("appInitToLibrary", ms: ReaderPerformance.libraryReadyMs)
            trace.metric("libraryMainCPU", ms: ReaderPerformance.libraryMainCPUMs)
        }
        // Task 0205: launch to the restore starting; launch to page is this plus totalMs.
        restoreLaunch = nil
        if operation == .openRestore, let launch = ReaderPerformance.launchStarted {
            trace.metric("appInitToRestore", ms: (CACurrentMediaTime() - launch) * 1000)
            restoreLaunch = launch
        }
        // Task 0195: counts, not ms. Ship with every open sample (and the
        // diagnostics upload), so device opens split by whether the pool was warm.
        trace.metric("pooledWebViewsAtTap", ms: Double(EPUBWebViewPool.count))
        pooledTakenAtTap = EPUBWebViewPool.takenCount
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
        let opened = completed && performance != nil
        if let taken = pooledTakenAtTap {
            performance?.metric("pooledWebViewsTaken", ms: Double(EPUBWebViewPool.takenCount - taken))
            pooledTakenAtTap = nil
        }
        // Task 0208: when this launch made the web views the restore took.
        if let launch = restoreLaunch {
            restoreLaunch = nil
            if let filled = EPUBWebViewPool.lastFilledAt, filled >= launch {
                performance?.record(["appInitToPoolFilled": (filled - launch) * 1000])
            }
        }
        performance?.finish(completed: completed)
        performance = nil
        // Task 0205: the footprint with the book on screen.
        if opened {
            ReaderMemoryMarks.resetTurns()
            ReaderMemoryMarks.record(.readerOpen)
        }
    }
}
