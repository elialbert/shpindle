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

    func recentEntries(since: Date?, limit: Int) async throws -> [DiagnosticsLogEntry] {
        guard limit > 0 else { return [] }   // defensive — never `suffix(<0)` downstream
        // Hop off any caller actor — the enumeration below is blocking.
        return try await Task.detached(priority: .userInitiated) {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let position = since.map { store.position(date: $0) }
            let entries = try store.getEntries(
                with: [], at: position, matching: Self.predicate())
            // Trim in batches (not per append) and stop at the time budget, so a
            // long-running process can't make the tap look dead.
            let deadline = Date().addingTimeInterval(Self.enumerationBudget)
            var window: [DiagnosticsLogEntry] = []
            for case let log as OSLogEntryLog in entries {
                window.append(DiagnosticsLogEntry(
                    date: log.date,
                    level: DiagnosticsLevel(log.level),
                    category: log.category,
                    message: log.composedMessage))
                if window.count >= limit * 2 { window = Self.keepNewest(window, limit: limit) }
                if Date() > deadline { break }
            }
            return Self.keepNewest(window, limit: limit)
        }.value
    }
}
