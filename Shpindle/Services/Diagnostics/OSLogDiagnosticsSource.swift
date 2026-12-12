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

    static func predicate() -> NSPredicate {
        NSPredicate(format: "subsystem IN %@", subsystems)
    }

    /// The newest `limit` entries, oldest→newest.
    static func keepNewest(_ entries: [DiagnosticsLogEntry], limit: Int) -> [DiagnosticsLogEntry] {
        entries.count > limit ? Array(entries.suffix(limit)) : entries
    }

    /// Takes entries NEWEST-first and returns up to `limit` of them, oldest→newest.
    /// Stops at `limit`, at the first entry older than `since`, or when `expired`
    /// turns true; because the input is newest-first, an early stop keeps the tail.
    static func collectNewest<S: Sequence>(
        _ newestFirst: S, limit: Int, since: Date?, expired: () -> Bool
    ) -> [DiagnosticsLogEntry] where S.Element == DiagnosticsLogEntry {
        var out: [DiagnosticsLogEntry] = []
        for entry in newestFirst {
            if let since, entry.date < since { break }
            out.append(entry)
            if out.count >= limit || expired() { break }
        }
        return out.reversed()
    }

    func recentEntries(since: Date?, limit: Int) async throws -> [DiagnosticsLogEntry] {
        guard limit > 0 else { return [] }   // defensive — never `suffix(<0)` downstream
        // Hop off any caller actor — the enumeration below is blocking.
        return try await Task.detached(priority: .userInitiated) {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            // Newest first, so the time budget can only cost the OLDEST lines.
            let entries = try store.getEntries(
                with: .reverse, at: nil, matching: Self.predicate())
            let deadline = Date().addingTimeInterval(Self.enumerationBudget)
            let mapped = entries.lazy.compactMap { $0 as? OSLogEntryLog }.map {
                DiagnosticsLogEntry(
                    date: $0.date, level: DiagnosticsLevel($0.level),
                    category: $0.category, message: $0.composedMessage)
            }
            return Self.collectNewest(
                mapped, limit: limit, since: since, expired: { Date() > deadline })
        }.value
    }
}
