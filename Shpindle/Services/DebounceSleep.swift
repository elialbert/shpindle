// Purpose: The sleep a debouncer waits on, injectable so tests advance time
// deterministically instead of racing the wall clock (task 0167).
// Production always uses `DebounceSleeper.system` (plain `Task.sleep`), so
// debounce intervals are unchanged.
//
// @coordinates-with ReaderPositionService.swift, SearchViewModel.swift,
//   ReadiumEPUBReaderViewModel.swift, TTSService.swift

import Foundation

/// Suspends for the given duration; throws `CancellationError` when cancelled.
typealias DebounceSleep = @Sendable (Duration) async throws -> Void

enum DebounceSleeper {
    /// The real clock for callers that used `Task.sleep(for:)` (ContinuousClock).
    static let system: DebounceSleep = { try await Task.sleep(for: $0) }

    /// For callers that used `Task.sleep(nanoseconds:)` (position saves): the
    /// same overload and clock as before, so a debounce does not count device sleep.
    static let uptime: DebounceSleep = { duration in
        let parts = duration.components
        let ns = UInt64(clamping: parts.seconds) &* 1_000_000_000 &+ UInt64(clamping: parts.attoseconds / 1_000_000_000)
        try await Task.sleep(nanoseconds: ns)
    }
}

extension Duration {
    /// A `Duration` from a nanosecond count (saturating at `Int64.max`).
    static func nanoseconds(clamping ns: UInt64) -> Duration {
        .nanoseconds(Int64(clamping: ns))
    }
}
