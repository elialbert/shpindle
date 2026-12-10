// Purpose: Persisted device-library bookkeeping for one account and device
// (task 0107, sync-protocol.md §21.4–§21.6): the desired-state snapshot and its
// `since_rev` high-water mark, the observation counter, the report outbox, the
// set of books last reported present, and per-book download backoff.
//
// Key decisions:
// - One JSON file per (account, device), written atomically. It sits in
//   Application Support, not Caches: `observation_seq` must never reset while
//   the device ID is reused (§21.5).
// - `observation_seq` is max(last + 1, wall-clock milliseconds), so even a lost
//   file does not send a regressing sequence unless the clock went back.
// - A snapshot from another tenant drops everything learnt in the old one; a
//   same-tenant epoch change drops the old outbox and backoff (§21.6 step 2:
//   never refresh an old op's epoch and replay it).
//
// @coordinates-with: ShpindexDeviceLibrary.swift, ShpindexDeviceLibraryWire.swift

import CryptoKit
import Foundation
import OSLog

struct ShpindexDeviceLibraryState: Codable, Sendable, Equatable {
    /// A report item waiting to be sent, bound to the context it was observed in.
    struct PendingReport: Codable, Sendable, Equatable {
        let context: ShpindexLibraryContext
        let item: ShpindexReportItem
    }

    /// A failed download of one intent revision. Not retried before `retryAt`.
    struct Failure: Codable, Sendable, Equatable {
        let rev: Int64
        var attempts: Int
        var retryAt: Date
    }

    static let firstRetryDelay: TimeInterval = 60
    static let maxRetryDelay: TimeInterval = 6 * 60 * 60

    /// Epoch and tenant of the stored snapshot.
    var context: ShpindexLibraryContext?
    /// `head_rev` of the last completed desired read; the next `since_rev`.
    var headRev: Int64 = 0
    /// Stored intents by lowercase server book id. Unset rows are kept so a delta can clear them.
    var intents: [String: ShpindexDesiredIntent] = [:]
    var lastObservationSeq: Int64 = 0
    var outbox: [PendingReport] = []
    /// Books whose latest report said present, so their later absence is reported (§21.5).
    var reportedPresent: Set<String> = []
    var failures: [String: Failure] = [:]
    /// The context in which a self-report was accepted (capability registration, §21.5).
    var registeredContext: ShpindexLibraryContext?

    mutating func nextObservationSeq(now: Date) -> Int64 {
        let clock = Int64((now.timeIntervalSince1970 * 1000).rounded(.down))
        lastObservationSeq = max(lastObservationSeq + 1, clock)
        return lastObservationSeq
    }

    /// Replaces the stored intents with a completed full snapshot (§21.4: only after the last page).
    mutating func adoptSnapshot(
        context newContext: ShpindexLibraryContext, headRev newHead: Int64,
        intents snapshot: [String: ShpindexDesiredIntent]
    ) {
        if let old = context, old != newContext {
            if old.tenantID != newContext.tenantID {
                reportedPresent = []
            }
            outbox = []
            failures = [:]
            registeredContext = nil
        }
        context = newContext
        headRev = newHead
        intents = snapshot
    }

    /// Merges a completed `since_rev` delta. Missing rows do not clear intents (§21.4).
    mutating func mergeDelta(headRev newHead: Int64, intents delta: [String: ShpindexDesiredIntent]) {
        for (id, intent) in delta where intent.rev >= (intents[id]?.rev ?? 0) {
            intents[id] = intent
        }
        headRev = max(headRev, newHead)
    }

    /// True when a download of this revision failed and its backoff has not elapsed.
    func isBackingOff(_ bookID: String, rev: Int64, now: Date) -> Bool {
        guard let failure = failures[bookID], failure.rev == rev else { return false }
        return now < failure.retryAt
    }

    mutating func recordFailure(_ bookID: String, rev: Int64, now: Date) {
        var failure = failures[bookID].flatMap { $0.rev == rev ? $0 : nil }
            ?? Failure(rev: rev, attempts: 0, retryAt: now)
        failure.attempts += 1
        let delay = min(Self.firstRetryDelay * pow(2, Double(failure.attempts - 1)), Self.maxRetryDelay)
        failure.retryAt = now.addingTimeInterval(delay)
        failures[bookID] = failure
    }
}

/// Loads and saves `ShpindexDeviceLibraryState` for one account and device.
struct ShpindexDeviceLibraryStateStore: Sendable {
    private static let logger = Logger(subsystem: "com.elialbert.shpindle", category: "DeviceLibrary")
    let url: URL

    init(accountKey: String, deviceID: String, root: URL? = nil) throws {
        let base = try root ?? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ).appending(path: "ShpindexDeviceLibrary", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let scope = SHA256.hash(data: Data("\(accountKey)\n\(deviceID)".utf8))
            .map { String(format: "%02x", $0) }.joined()
        url = base.appending(path: "\(scope).json")
    }

    func load() -> ShpindexDeviceLibraryState {
        guard FileManager.default.fileExists(atPath: url.path) else { return ShpindexDeviceLibraryState() }
        do {
            return try JSONDecoder().decode(ShpindexDeviceLibraryState.self, from: Data(contentsOf: url))
        } catch {
            Self.logger.error("Device library: could not read saved state; starting fresh")
            return ShpindexDeviceLibraryState()
        }
    }

    func save(_ state: ShpindexDeviceLibraryState) throws {
        try JSONEncoder().encode(state).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
