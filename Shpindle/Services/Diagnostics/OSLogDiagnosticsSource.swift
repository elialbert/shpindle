// Purpose: Feature #96 WI-1 — the production `DiagnosticsLogSource` that reads
// the app's OWN current-process `Logger` entries back via `OSLogStore`.
//
// Key decisions:
// - Scope `.currentProcessIdentifier` → CURRENT SESSION only (Gate-2 Critical:
//   it does NOT read prior launches / a pre-crash trail). That serves the
//   "view this run's runtime context" need; cross-launch forensics is out of scope.
// - `nonisolated` / off-main (Gate-2 Medium): `OSLogStore.getEntries` enumeration
//   is synchronous + blocking, so it runs on a background executor (the `async`
//   protocol method hops off the caller's actor). No entitlement is required for
//   `.currentProcessIdentifier` on iOS (target 17.0).
// - Retrieval contract: `OSLogStore(scope:)` → `position(date:)` → `getEntries(
//   with:at:matching:)` with a `subsystem == "com.elialbert.shpindle"` predicate →
//   `compactMap { $0 as? OSLogEntryLog }` (the only entry type carrying level +
//   category + composedMessage).
//
// @coordinates-with: DiagnosticsLogSource.swift, DiagnosticsLogStore.swift

import Foundation
import OSLog

/// Reads the app's own current-process log via `OSLogStore`. The OS boundary —
/// mocked behind `DiagnosticsLogSource` in tests; not unit-tested here.
struct OSLogDiagnosticsSource: DiagnosticsLogSource {
    /// The subsystem every Shpindle `Logger` uses (rule 50 §7).
    static let subsystem = "com.elialbert.shpindle"
    /// The pre-rebrand bundle id; `Logger`s that took `Bundle.main.bundleIdentifier`
    /// logged under it.
    static let legacySubsystem = "com.vreader.app"
    static let subsystems = [subsystem, legacySubsystem]
    /// Longest the blocking enumeration may run before returning what it has.
    static let enumerationBudget: TimeInterval = 8

    /// Category of the account-boundary markers.
    static let boundaryCategory = "DiagnosticsBoundary"

    func markBoundary(_ token: String) {
        // Notice level: the store keeps it at least as long as the lines around it.
        Logger(subsystem: Self.subsystem, category: Self.boundaryCategory)
            .notice("\(token, privacy: .public)")
    }

    static func predicate() -> NSPredicate {
        NSPredicate(format: "subsystem IN %@", subsystems)
    }

    /// The newest `limit` entries, oldest→newest.
    static func keepNewest(_ entries: [DiagnosticsLogEntry], limit: Int) -> [DiagnosticsLogEntry] {
        entries.count > limit ? Array(entries.suffix(limit)) : entries
    }

    /// Returns up to `limit` of the newest entries, oldest→newest, whichever order
    /// the input arrives in (`.reverse` is ignored for the current-process scope).
    /// Direction comes from the first two entries: later second = ascending.
    /// Descending stops early at `limit`, at the first entry older than `since`, or
    /// when `expired` turns true (the tail is already kept). Ascending keeps a
    /// trimmed sliding window, skips entries older than `since`, and stops when
    /// `expired` turns true.
    /// Pass `ascending` when the order is known: a clock set back between the first two
    /// entries would otherwise read as descending.
    static func collectNewest<S: Sequence>(
        _ entries: S, limit: Int, since: Date?, ascending known: Bool? = nil, expired: () -> Bool
    ) -> [DiagnosticsLogEntry] where S.Element == DiagnosticsLogEntry {
        guard limit > 0 else { return [] }
        var iterator = entries.makeIterator()
        guard let first = iterator.next() else { return [] }
        var pending = [first]
        if let second = iterator.next() { pending.append(second) }
        let ascending = known ?? (pending.count == 2 && pending[1].date > pending[0].date)

        var out: [DiagnosticsLogEntry] = []
        func visit(_ entry: DiagnosticsLogEntry) -> Bool {   // false = stop
            if let since, entry.date < since { return ascending }   // skip vs stop
            out.append(entry)
            if ascending {
                if out.count >= limit * 2 { out = keepNewest(out, limit: limit) }
            } else if out.count >= limit {
                return false
            }
            return !expired()
        }
        var go = true
        for entry in pending where go { go = visit(entry) }
        while go, let entry = iterator.next() { go = visit(entry) }
        return ascending ? keepNewest(out, limit: limit) : out.reversed()
    }

    func recentEntries(since: Date?, limit: Int) async throws -> [DiagnosticsLogEntry] {
        guard limit > 0 else { return [] }   // defensive — never `suffix(<0)` downstream
        // Hop off any caller actor — the enumeration below is blocking.
        return try await Task.detached(priority: .utility) {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            // Oldest first (`.reverse` is ignored for this scope), so a read cut short by
            // the time budget is missing the NEWEST lines.
            let entries = try store.getEntries(at: nil, matching: Self.predicate())
            let deadline = Date().addingTimeInterval(Self.enumerationBudget)
            let mapped = entries.lazy.compactMap { $0 as? OSLogEntryLog }.map {
                DiagnosticsLogEntry(
                    date: $0.date, level: DiagnosticsLevel($0.level),
                    category: $0.category, message: $0.composedMessage)
            }
            return Self.collectNewest(
                mapped, limit: limit, since: since, ascending: true, expired: { Date() > deadline })
        }.value
    }
}
