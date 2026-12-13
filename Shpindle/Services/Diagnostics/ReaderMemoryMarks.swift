// Purpose: Task 0205. The app's memory footprint at the moments that matter
// (library shown, book open, every 50 page turns, reader closed, background,
// memory warning), as `memory` perf samples. They ride the existing perf ring
// and diagnostics upload, so device numbers arrive without anyone relaying them.
//
// Key decisions:
// - `phys_footprint` (TASK_VM_INFO) is what jetsam compares with the limit; the
//   WebContent processes are separate and not counted here.
// - One sample per mark: phase key = the mark, value = MB (like 0195's counts,
//   the perf schema's `phasesMs` carries a non-ms number). No titles or ids.
// - DEBUG: live reader objects (weakly tracked) ride along as counts, so a test
//   can tell a closed reader that was not freed; the render log gets a line too.
//
// @coordinates-with: ReaderPerformance.swift, LibraryView.swift,
//   ReaderOpenTrace.swift, ReaderMemoryPressure.swift

import Darwin
import Foundation

enum MemoryFootprint {
    /// The process's physical footprint in bytes, or nil if the kernel refuses.
    static func currentBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return info.phys_footprint
    }

    static func currentMB() -> Double? {
        currentBytes().map { (Double($0) / 1_048_576 * 10).rounded() / 10 }
    }
}

@MainActor
enum ReaderMemoryMarks {
    enum Point: String, CaseIterable {
        case library, readerOpen, turns50, readerClosed, background, memoryWarning
    }

    static let turnsPerMark = 50
    private static var turnsSinceMark = 0

    /// Records one `memory` sample for `point`.
    static func record(_ point: Point) {
        guard let megabytes = MemoryFootprint.currentMB() else { return }
        let trace = ReaderPerformance(.memory, includesBook: false)
        var values = [point.rawValue: megabytes]
        #if DEBUG
        for (kind, count) in LiveReaderObjects.counts() { values["live." + kind] = Double(count) }
        ReaderRenderRecorder.memory(point: point.rawValue, megabytes: megabytes, live: LiveReaderObjects.counts())
        #endif
        trace.record(values)
        trace.finish()
    }

    /// A page turn finished; every `turnsPerMark` turns records `turns50`.
    static func noteTurn() {
        turnsSinceMark += 1
        guard turnsSinceMark >= turnsPerMark else { return }
        turnsSinceMark = 0
        record(.turns50)
    }

    /// A new book opened: the turn count starts again.
    static func resetTurns() { turnsSinceMark = 0 }

    /// Task 0209: how long after the library's pool refill a closed reader is
    /// given to let go before `readerClosed` is taken. The close save holds the
    /// view model and publication about 1 s past the pop (0205's leak test), so a
    /// mark at the refill measured a reader that was still alive.
    static let closedSettleDelay: Duration = .seconds(2)

    /// Task 0209: the footprint once a closed reader is gone: waits
    /// `closedSettleDelay`, then records `readerClosed`. Skipped (returns false)
    /// when the wait is cancelled or a reader opened in the meantime.
    static func readerClosedSettled(
        sleep: DebounceSleep = DebounceSleeper.system,
        isLibraryShowing: () -> Bool
    ) async -> Bool {
        do { try await sleep(closedSettleDelay) } catch { return false }
        guard isLibraryShowing() else { return false }
        record(.readerClosed)
        return true
    }
}

#if DEBUG
/// Task 0205: weak references to the reader's big objects, by kind, so a test
/// can see that a closed reader was freed.
@MainActor
enum LiveReaderObjects {
    private final class WeakBox {
        weak var object: AnyObject?
        init(_ object: AnyObject) { self.object = object }
    }

    private static var boxes: [String: [WeakBox]] = [:]

    static func track(_ object: AnyObject, as kind: String) {
        var list = boxes[kind, default: []].filter { $0.object != nil }
        guard !list.contains(where: { $0.object === object }) else { return }
        list.append(WeakBox(object))
        boxes[kind] = list
    }

    /// Live objects by kind (kinds ever tracked, zeros included).
    static func counts() -> [String: Int] {
        boxes.mapValues { $0.filter { $0.object != nil }.count }
    }
}
#endif
