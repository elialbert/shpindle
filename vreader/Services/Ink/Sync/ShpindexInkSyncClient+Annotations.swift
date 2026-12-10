// Purpose: Pushes highlight, note and bookmark ops to `POST /v1/sync/push`
// (task 0095, booksync §7.3, §8, §16.2, §16.5), after the once-per-account
// backfill, with one Copy Logs line per attempt.
//
// @coordinates-with: ShpindexInkSyncClient.swift, ShpindexAnnotationSync.swift,
//   PersistenceActor+ShpindexAnnotations.swift

import Foundation

extension ShpindexInkSyncClient {
    /// Rounds per push: an op answered `retry` waits for the next sync, and a
    /// delete queued behind a sent create goes in the next round.
    private static let maxAnnotationPushRounds = 8
    /// Headroom under the 4 MiB request cap for the envelope.
    private static let annotationBatchByteBudget = 3 * 1024 * 1024

    @discardableResult
    func pushAnnotations(allowRecovery: Bool = true) async throws -> ShpindexAnnotationPushSummary {
        var summary = ShpindexAnnotationPushSummary()
        guard let annotations = store as? any ShpindexAnnotationPersisting else { return summary }
        if let queued = try await annotations.backfillAnnotationsIfNeeded() {
            summary.backfilled = queued
        }

        var deferred = Set<UUID>()
        for _ in 0..<Self.maxAnnotationPushRounds {
            let records = try await annotations.claimAnnotationOpsForPush(
                excluding: deferred, maxCount: maxPushBatchSize,
                maxBytes: min(maxPushRequestBytes, Self.annotationBatchByteBudget)
            )
            guard !records.isEmpty else { break }
            for record in records { summary.sent.add(record.kind, deleted: record.isDelete) }

            let state = try await store.fetchInkSyncState()
            let ops = records.compactMap { try? JSONDecoder().decode(ShpindexJSONValue.self, from: $0.body) }
            let body = try compactEncoder().encode(ShpindexAnnotationPushRequest(epoch: state.syncEpoch, ops: ops))
            let request = ShpindexHTTPRequest(
                method: "POST", url: try buildURL(path: "/v1/sync/push"),
                headers: authHeaders(contentType: "application/json"), body: body
            )
            let response: ShpindexHTTPResponse
            do {
                response = try await transport.send(request)
                if response.statusCode == 410 {
                    guard allowRecovery else { throw ShpindexSyncError.recoveryLoopExceeded }
                    logger.notice("Annotation push: 410, rebuilding after epoch change")
                    _ = try await recoverFromEpochChanged(storedTenantId: state.tenantId)
                    let retried = try await pushAnnotations(allowRecovery: false)
                    return summary.merging(retried)
                }
                try validateOKResponse(response)
            } catch {
                logger.error(
                    "Annotation push failed: sent \(summary.sent.logDescription, privacy: .public), error \(String(describing: error), privacy: .public)"
                )
                throw error
            }
            let decoded: ShpindexPushResponse
            do {
                decoded = try JSONDecoder().decode(ShpindexPushResponse.self, from: response.body)
            } catch {
                logger.error("Annotation push: undecodable response")
                throw ShpindexSyncError.decodingError(error.localizedDescription)
            }

            let byOpId = Dictionary(
                records.map { ($0.opId.uuidString.lowercased(), $0) }, uniquingKeysWith: { first, _ in first }
            )
            var outcomes: [ShpindexAnnotationPushOutcome] = []
            var answered = Set<UUID>()
            for result in decoded.results {
                guard let key = result.opId?.lowercased(), let record = byOpId[key] else { continue }
                answered.insert(record.annotationId)
                switch result.status {
                case "applied": summary.applied += 1
                case "merged": summary.merged += 1
                case "conflict": summary.conflict += 1
                case "gone": summary.gone += 1
                case "rejected":
                    summary.rejected += 1
                    logger.error(
                        "Annotation push op \(key, privacy: .public) (\(record.kind.rawValue, privacy: .public)) rejected: \(result.error?.errorCode ?? "unknown", privacy: .public)"
                    )
                default:
                    summary.retry += 1
                    deferred.insert(record.annotationId)
                }
                outcomes.append(ShpindexAnnotationPushOutcome(
                    opId: record.opId, annotationId: record.annotationId, status: result.status,
                    rev: result.rev, bookId: result.bookId, entity: result.entity?.toPulledAnnotation()
                ))
            }
            // An op the server did not answer is resent unchanged next sync.
            for record in records where !answered.contains(record.annotationId) {
                deferred.insert(record.annotationId)
            }
            try await annotations.applyAnnotationPushOutcomes(outcomes)
        }

        let queue = try await annotations.annotationQueueCounts()
        if summary.sent.total == 0 {
            logger.notice(
                "Annotation push: nothing sent, pending \(queue.pending, privacy: .public), waiting for book link \(queue.waitingForBook, privacy: .public)"
            )
        } else {
            logger.notice(
                "Annotation push: sent \(summary.sent.logDescription, privacy: .public); applied \(summary.applied, privacy: .public), merged \(summary.merged, privacy: .public), conflict \(summary.conflict, privacy: .public), gone \(summary.gone, privacy: .public), rejected \(summary.rejected, privacy: .public), retry \(summary.retry, privacy: .public); still pending \(queue.pending, privacy: .public), waiting for book link \(queue.waitingForBook, privacy: .public)"
            )
        }
        return summary
    }
}

extension ShpindexAnnotationPushSummary {
    func merging(_ other: ShpindexAnnotationPushSummary) -> ShpindexAnnotationPushSummary {
        var merged = self
        if let queued = other.backfilled { merged.backfilled = (merged.backfilled ?? 0) + queued }
        merged.sent.highlights += other.sent.highlights
        merged.sent.notes += other.sent.notes
        merged.sent.bookmarks += other.sent.bookmarks
        merged.sent.deleted += other.sent.deleted
        merged.applied += other.applied
        merged.merged += other.merged
        merged.conflict += other.conflict
        merged.gone += other.gone
        merged.rejected += other.rejected
        merged.retry += other.retry
        return merged
    }
}

struct ShpindexAnnotationPushRequest: Encodable, Sendable {
    let epoch: String?
    let ops: [ShpindexJSONValue]

    private enum CodingKeys: String, CodingKey { case epoch, ops }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let epoch, !epoch.isEmpty { try container.encode(epoch, forKey: .epoch) }
        try container.encode(ops, forKey: .ops)
    }
}
