// Purpose: Task 0188 — hands finished `ReaderPerformance` samples to the diagnostics
// uploader. The 200-sample ring behind "Copy performance log" can wrap between
// uploads, so while uploads may happen every finished sample is also appended here and
// the uploader takes them all (the take is the per-kind cursor: each sample leaves once).
//
// Key decisions:
// - Lock-protected, not main-actor: `finish()` (main) only appends a small value under
//   an unfair lock, and the uploader (background actor) drains without a main hop.
// - Samples are kept as values and encoded by the uploader, so no JSON work runs on main.
// - Off by default: nothing is stored until a signed-in account might be allowed
//   (`setCapturing(true)`); the server flag turns it off again and drops what was kept.
// - Bounded: the oldest samples are dropped past `maxRecords`.
//
// @coordinates-with: ReaderPerformance.swift, DiagnosticsUploader.swift

import Foundation
import os

struct PerformanceUploadRecord: Sendable {
    let date: Date
    let sample: ReaderPerformance.Sample
}

final class PerformanceUploadBuffer: Sendable {
    static let maxRecords = 5000

    private struct State {
        var capturing = false
        var records: [PerformanceUploadRecord] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var isCapturing: Bool { state.withLock { $0.capturing } }

    /// Turning capture off also drops what is held.
    func setCapturing(_ on: Bool) {
        state.withLock {
            $0.capturing = on
            if !on { $0.records.removeAll() }
        }
    }

    func append(_ sample: ReaderPerformance.Sample, at date: Date = Date()) {
        state.withLock {
            guard $0.capturing else { return }
            $0.records.append(PerformanceUploadRecord(date: date, sample: sample))
            if $0.records.count > Self.maxRecords { $0.records.removeFirst($0.records.count - Self.maxRecords) }
        }
    }

    /// Takes every held record, oldest first.
    func drain() -> [PerformanceUploadRecord] {
        state.withLock {
            let taken = $0.records
            $0.records.removeAll()
            return taken
        }
    }
}
