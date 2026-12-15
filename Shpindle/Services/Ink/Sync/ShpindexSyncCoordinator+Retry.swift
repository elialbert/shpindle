// Purpose: Task 0218 — the pure parts of buffering sync while Shpindex is unreachable:
// the backoff schedule, the quiet Settings status line ("N changes waiting to sync ·
// last synced …"), the sync-failure log line, and the count of waiting changes across
// every outbox. The retry triggers themselves live in ShpindexSyncCoordinator.swift.
//
// @coordinates-with: ShpindexSyncCoordinator.swift, ShpindexNetworkMonitor.swift,
//   SettingsView.swift, ShpindexAccountView.swift

import Foundation

extension ShpindexSyncCoordinator {
    /// How long a network change must settle before a retry: Tailscale coming up
    /// reports several paths in a row.
    static let networkChangeSettle: Duration = .seconds(2)

    /// Owner may flip: show the waiting-changes line in Settings when anything is queued.
    static let showsPendingStatus = true

    /// Seconds before the next automatic try after `failures` failed syncs in a row
    /// (before jitter): 10, 20, 40, 80, 160, then 320 at most.
    nonisolated static func networkBackoff(failures: Int) -> Double {
        Double(5 * (1 << min(max(failures, 1), 6)))
    }

    /// The Settings line while changes wait, or nil when nothing does.
    var pendingStatusText: String? {
        guard Self.showsPendingStatus, account != nil, !requiresSignIn else { return nil }
        return Self.pendingStatusText(pending: pendingChanges, lastSync: lastSync)
    }

    nonisolated static func pendingStatusText(pending: Int, lastSync: Date?, now: Date = Date()) -> String? {
        guard pending > 0 else { return nil }
        let changes = pending == 1 ? "1 change waiting to sync" : "\(pending) changes waiting to sync"
        guard let lastSync else { return changes + " · not synced yet" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return changes + " · last synced " + formatter.localizedString(for: lastSync, relativeTo: now)
    }

    /// One line per failed sync, for Copy Logs and diagnostics. Carries no server text
    /// (`shpindexLogSummary`) and no book content.
    nonisolated static func failureLogLine(
        error: any Error, pending: Int, failures: Int, retryIn: Double?, failingSince: Date
    ) -> String {
        let since = ISO8601DateFormatter().string(from: failingSince)
        let retry = retryIn.map { "retry in \(Int($0.rounded()))s" } ?? "retry at next foreground"
        return "Sync failed: \(error.shpindexLogSummary), pending \(pending), failures \(failures) since \(since), \(retry)"
    }

    /// Everything waiting to go to the server: positions, highlights/notes/bookmarks,
    /// ink, settings, reading sessions and status, and manual library actions.
    static func countPending(
        store: PersistenceActor, prefs: ShpindexPrefsSync?, readingStats: ReadingStatsStore?,
        deviceLibrary: ShpindexDeviceLibrary?
    ) async -> Int {
        var count = (try? await store.pendingPositionOpCount()) ?? 0
        count += (try? await store.annotationQueueCounts().pending) ?? 0
        count += (try? await store.fetchPendingInkOutboxOps().count) ?? 0
        count += prefs?.pendingCount ?? 0
        if let readingStats {
            count += await readingStats.queuedSessions.count + readingStats.pendingEdits.count
        }
        count += deviceLibrary?.pendingManualIntentCount ?? 0
        return count
    }
}
