// Purpose: Task 0180 — pushes queued reading sessions (`session/add`, §24.4) and
// reading-status edits (`book_state/update`, §24.3) in the normal sync cycle,
// after ink, annotations and positions.
//
// Result handling (§7.3, §24.4): a session leaves the queue on `applied` (also a
// replay of one the server already has), on `rejected` (e.g.
// `session_id_reused`, logged, never retried) and on `gone`; `retry` keeps it.
// A status edit adopts the server entity on `conflict`, like other book states.
// A 410 runs the §9 recovery once and pushes again.
//
// Each request skips the ops already sent in this cycle, and the store hands
// out sessions round robin across requests and syncs, so ops answering `retry`
// (or unanswered) never keep the rest from being tried (§24.4: a session never
// blocks other ops).
//
// @coordinates-with: ReadingStatsStore.swift, ShpindexInkSyncClient.swift

import Foundation

struct ShpindexReadingStatsPushSummary: Equatable, Sendable {
    var sent = 0, applied = 0, dropped = 0, retry = 0, unanswered = 0
}

extension ShpindexInkSyncClient {
    /// Most requests one pass sends (each up to `ReadingStatsStore.maxOpsPerPush` ops).
    static let maxReadingStatsPushRounds = 10

    @discardableResult
    func pushReadingStats(allowRecovery: Bool = true) async throws -> ShpindexReadingStatsPushSummary {
        var summary = ShpindexReadingStatsPushSummary()
        guard let stats = readingStats else { return summary }
        var recoveryAllowed = allowRecovery
        var rounds = 0
        var attempted = Set<ReadingStatsPushOp.Target>()
        while rounds < Self.maxReadingStatsPushRounds {
            rounds += 1
            let ops = await stats.claimPushOps(excluding: attempted)
            guard !ops.isEmpty else { break }
            let state = try await store.fetchInkSyncState()
            var envelope: [String: ShpindexJSONValue] = ["ops": .array(ops.map(\.json))]
            if let epoch = state.syncEpoch, !epoch.isEmpty { envelope["epoch"] = .string(epoch) }
            let body = try compactEncoder().encode(ShpindexJSONValue.object(envelope))
            let request = ShpindexHTTPRequest(
                method: "POST", url: try buildURL(path: "/v1/sync/push"),
                headers: authHeaders(contentType: "application/json"), body: body
            )
            let response: ShpindexHTTPResponse
            do {
                response = try await transport.send(request)
                if response.statusCode == 410 {
                    guard recoveryAllowed else { throw ShpindexSyncError.recoveryLoopExceeded }
                    recoveryAllowed = false
                    logger.notice("Reading stats push: 410, rebuilding after epoch change")
                    _ = try await recoverFromEpochChanged(storedTenantId: state.tenantId)
                    attempted = []   // the recovery re-made every op
                    continue
                }
                try validateOKResponse(response)
            } catch {
                logger.error("Reading stats push failed: sent \(ops.count, privacy: .public), error \(error.shpindexLogSummary, privacy: .public)")
                throw error
            }
            let decoded: ShpindexPushResponse
            do {
                decoded = try JSONDecoder().decode(ShpindexPushResponse.self, from: response.body)
            } catch {
                logger.error("Reading stats push: undecodable response")
                throw ShpindexSyncError.decodingError(error.localizedDescription)
            }
            summary.sent += ops.count
            attempted.formUnion(ops.map(\.target))
            var results: [String: ShpindexPushOpResult] = [:]
            for result in decoded.results {
                if let key = result.opId?.lowercased() { results[key] = result }
            }
            for op in ops {
                guard let result = results[op.opId.uuidString.lowercased()] else {
                    summary.unanswered += 1
                    continue
                }
                let code = result.error?.errorCode ?? result.status
                switch op.target {
                case .session(let id):
                    let outcome: ReadingStatsStore.SessionOutcome
                    switch result.status {
                    case "applied", "merged": outcome = .applied
                    case "rejected", "gone", "conflict": outcome = .dropped(code)
                    default: outcome = .retry
                    }
                    await stats.sessionResult(id, opId: op.opId, outcome: outcome)
                    count(outcome, into: &summary)
                case .status(let key):
                    let row = result.entity?.toReadingStatsBookState()
                    // A `book_state` result names no book unless the op sent a sha256 (§7.3).
                    let bookId = result.bookId ?? row?.bookId ?? op.bookId
                    switch result.status {
                    case "applied", "merged":
                        await stats.statusResult(fingerprintKey: key, opId: op.opId,
                                                 outcome: .applied(bookId: bookId, rev: result.rev, row: row))
                        summary.applied += 1
                    case "conflict":
                        await stats.statusResult(fingerprintKey: key, opId: op.opId, outcome: .conflict(row: row))
                        summary.applied += 1
                    case "gone":
                        await stats.statusResult(fingerprintKey: key, opId: op.opId, outcome: .gone(bookId: bookId))
                        summary.dropped += 1
                    case "rejected":
                        await stats.statusResult(fingerprintKey: key, opId: op.opId, outcome: .rejected(code))
                        summary.dropped += 1
                    default:
                        await stats.statusResult(fingerprintKey: key, opId: op.opId, outcome: .retry)
                        summary.retry += 1
                    }
                }
            }
        }
        if summary.sent > 0 {
            logger.notice("Reading stats push: sent \(summary.sent, privacy: .public), applied \(summary.applied, privacy: .public), dropped \(summary.dropped, privacy: .public), retry \(summary.retry, privacy: .public), unanswered \(summary.unanswered, privacy: .public)")
        }
        return summary
    }

    private func count(_ outcome: ReadingStatsStore.SessionOutcome, into summary: inout ShpindexReadingStatsPushSummary) {
        switch outcome {
        case .applied: summary.applied += 1
        case .dropped: summary.dropped += 1
        case .retry: summary.retry += 1
        }
    }

    /// §9 / §24.4: a completed full resync, before the sync store applies it
    /// (book links still describe the state before it). Throws when the store
    /// cannot save, so the resync is not committed.
    func readingStatsSnapshot(_ snapshot: InkPullChangeBatch, recovery: ReadingStatsRecovery) async throws {
        try await readingStats?.applySnapshot(
            snapshot.bookStates, books: snapshot.books, recovery: recovery,
            context: ReadingStatsServerContext(tenant: snapshot.tenantId, epoch: snapshot.epoch)
        )
    }
}
