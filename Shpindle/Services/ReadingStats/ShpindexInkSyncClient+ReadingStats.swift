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
// @coordinates-with: ReadingStatsStore.swift, ShpindexInkSyncClient.swift

import Foundation

struct ShpindexReadingStatsPushSummary: Equatable, Sendable {
    var sent = 0, applied = 0, dropped = 0, retry = 0, unanswered = 0
}

extension ShpindexInkSyncClient {
    /// Most requests one pass sends.
    static let maxReadingStatsPushRounds = 10

    @discardableResult
    func pushReadingStats(allowRecovery: Bool = true) async throws -> ShpindexReadingStatsPushSummary {
        var summary = ShpindexReadingStatsPushSummary()
        guard let stats = readingStats else { return summary }
        var recoveryAllowed = allowRecovery
        var rounds = 0
        while rounds < Self.maxReadingStatsPushRounds {
            rounds += 1
            let state = try await store.fetchInkSyncState()
            let ops = await stats.claimPushOps(tenantId: state.tenantId)
            guard !ops.isEmpty else { break }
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
            var results: [String: ShpindexPushOpResult] = [:]
            for result in decoded.results {
                if let key = result.opId?.lowercased() { results[key] = result }
            }
            var allFinished = true
            for op in ops {
                guard let result = results[op.opId.uuidString.lowercased()] else {
                    summary.unanswered += 1
                    allFinished = false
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
                    count(outcome, into: &summary, finished: &allFinished)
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
                        allFinished = false
                    }
                }
            }
            // More may wait behind a full batch; anything kept for retry waits for the next sync.
            if !allFinished || ops.count < ReadingStatsStore.maxOpsPerPush { break }
        }
        if summary.sent > 0 {
            logger.notice("Reading stats push: sent \(summary.sent, privacy: .public), applied \(summary.applied, privacy: .public), dropped \(summary.dropped, privacy: .public), retry \(summary.retry, privacy: .public), unanswered \(summary.unanswered, privacy: .public)")
        }
        return summary
    }

    private func count(
        _ outcome: ReadingStatsStore.SessionOutcome, into summary: inout ShpindexReadingStatsPushSummary,
        finished: inout Bool
    ) {
        switch outcome {
        case .applied: summary.applied += 1
        case .dropped: summary.dropped += 1
        case .retry:
            summary.retry += 1
            finished = false
        }
    }

    /// §9: every full resync snapshot replaces the pulled book states. After an
    /// epoch or tenant change queued ops go out with fresh op ids (§24.4).
    func readingStatsSnapshot(_ snapshot: InkPullChangeBatch, freshOpIds: Bool) async {
        await readingStats?.applySnapshot(snapshot.bookStates, freshOpIds: freshOpIds)
    }
}
