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

    /// Fixed-size ring: an append past the cap overwrites the oldest in O(1).
    private struct State {
        var capturing = false
        var slots: [PerformanceUploadRecord?] = []
        var head = 0     // index of the oldest record
        var count = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var isCapturing: Bool { state.withLock { $0.capturing } }

    /// Turning capture off also drops what is held (released outside the lock).
    func setCapturing(_ on: Bool) {
        let released: State = state.withLock {
            $0.capturing = on
            guard !on else { return State(capturing: true) }
            var old = State(capturing: false)
            swap(&old.slots, &$0.slots)
            $0.head = 0
            $0.count = 0
            return old
        }
        _ = released    // deallocates here, after the lock is gone
    }

    func append(_ sample: ReaderPerformance.Sample, at date: Date = Date()) {
        let record = PerformanceUploadRecord(date: date, sample: sample)
        let displaced: PerformanceUploadRecord? = state.withLock {
            guard $0.capturing else { return nil }
            if $0.slots.isEmpty { $0.slots = Array(repeating: nil, count: Self.maxRecords) }
            if $0.count < Self.maxRecords {
                $0.slots[($0.head + $0.count) % Self.maxRecords] = record
                $0.count += 1
                return nil
            }
            let old = $0.slots[$0.head]
            $0.slots[$0.head] = record
            $0.head = ($0.head + 1) % Self.maxRecords
            return old
        }
        _ = displaced
    }

    /// Takes every held record, oldest first.
    func drain() -> [PerformanceUploadRecord] {
        state.withLock { s in
            guard s.count > 0 else { return [] }
            var out: [PerformanceUploadRecord] = []
            out.reserveCapacity(s.count)
            for i in 0..<s.count {
                let index = (s.head + i) % Self.maxRecords
                if let r = s.slots[index] { out.append(r) }
                s.slots[index] = nil
            }
            s.head = 0
            s.count = 0
            return out
        }
    }
}
