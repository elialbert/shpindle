// Purpose: Actor-isolated shpindex HTTP sync client for `kind: "ink"` annotations
// and read-only teammate ink feed (`GET /v1/sync/changes`, `POST /v1/sync/push`,
// `GET /v1/team/changes`), including whole-record conflict/gone handling, privacy
// eviction (`team_member`), atomic teammate snapshot replacement, and full §9
// resync reconciliations (`pruned`, `epoch_changed`, `tenant_changed`,
// `tenant_and_epoch_changed`) (task 0023 §4).
//
// @coordinates-with: ShpindexHTTPTransport.swift, ShpindexInkWireDTOs.swift,
//   InkRecords.swift, PersistenceActor+Ink.swift, PersistenceActor+InkReconcile.swift

import Foundation
import OSLog

/// Summary of a push batch execution.
struct ShpindexPushSummary: Equatable, Sendable {
    var appliedCount: Int = 0
    var mergedCount: Int = 0
    var conflictAdoptedCount: Int = 0
    var goneDeletedCount: Int = 0
    var rejectedClearedCount: Int = 0
    var retryKeptCount: Int = 0
    var triggeredEpochRecovery: Bool = false
    var triggeredTenantAndEpochRecovery: Bool = false
}

/// Summary of a pull execution.
struct ShpindexPullSummary: Equatable, Sendable {
    var pagesFetched: Int = 0
    var inkUpsertsApplied: Int = 0
    var tombstonesApplied: Int = 0
    var recoveryReason: ShpindexCursorExpiredReason?
    /// Highlight, note and bookmark rows in the feed; `deleted` counts every annotation tombstone (task 0095).
    var annotations = ShpindexAnnotationKindCounts()
}

/// Summary of a reading-position push (task 92).
struct ShpindexPositionPushSummary: Equatable, Sendable {
    var sent = 0, applied = 0, conflict = 0, gone = 0, rejected = 0, retry = 0
}

/// Summary of a teammate feed pull execution.
struct ShpindexTeamPullSummary: Equatable, Sendable {
    var pagesFetched: Int = 0
    var eventsApplied: Int = 0
    var performedSnapshotReplacement: Bool = false
}

/// Shpindex v1 HTTP sync client: ink, highlights, notes, bookmarks, positions and the teammate ink feed.
actor ShpindexInkSyncClient {
    /// Maximum encoded JSON body size for `POST /v1/sync/push` per sync-protocol.md §7.3 (4 MiB).
    static let defaultMaxPushRequestBytes: Int = 4 * 1024 * 1024

    private let baseURL: URL
    private let bearerToken: String
    let transport: any ShpindexHTTPTransport
    let store: any InkPersisting
    private let pageLimit: Int
    let maxPushBatchSize: Int
    let maxPushRequestBytes: Int
    /// Task 0111: preference sync rides this cycle (§23.8 rule 4, §23.7).
    let prefs: ShpindexPrefsSync?
    /// Task 0180: reading sessions and status ride this cycle (§24.4).
    let readingStats: ReadingStatsStore?
    /// This device's id on the server (task 0219).
    let ownDeviceId: String?
    /// The signed-in user (task 0222: a book you added yourself is not news).
    let ownUserId: String?
    /// When this account last finished a sync on this device, before this client existed
    /// (task 0238): the team high-water mark's fallback after an update from a build without one.
    let previousSyncAt: Date?
    let logger = TailLogger(subsystem: "com.elialbert.shpindle", category: "ShpindexInkSync")

    init(
        baseURL: URL,
        bearerToken: String,
        transport: any ShpindexHTTPTransport = URLSessionShpindexTransport(),
        store: any InkPersisting,
        pageLimit: Int = 500,
        maxPushBatchSize: Int = 500,
        maxPushRequestBytes: Int = ShpindexInkSyncClient.defaultMaxPushRequestBytes,
        prefs: ShpindexPrefsSync? = nil,
        readingStats: ReadingStatsStore? = nil,
        ownDeviceId: String? = nil,
        ownUserId: String? = nil,
        previousSyncAt: Date? = nil
    ) {
        self.previousSyncAt = previousSyncAt
        self.ownDeviceId = ownDeviceId
        self.ownUserId = ownUserId
        self.prefs = prefs
        self.readingStats = readingStats
        self.baseURL = baseURL
        self.bearerToken = bearerToken
        self.transport = transport
        self.store = store
        self.pageLimit = min(max(1, pageLimit), 1000)
        self.maxPushBatchSize = min(max(1, maxPushBatchSize), 500)
        self.maxPushRequestBytes = max(1, maxPushRequestBytes)
    }

    // MARK: - Combined Sync Cycle

    @discardableResult
    func syncAll() async throws -> (pull: ShpindexPullSummary, push: ShpindexPushSummary, team: ShpindexTeamPullSummary) {
        if let prefs {
            try await prefs.syncBeforePull(ShpindexPrefsHTTP(baseURL: baseURL, token: bearerToken, transport: transport))
        }
        let pull = try await pullChanges()
        let push = try await pushOutboxLogged()
        try await pushAnnotations()
        try await pushPositions()
        try await pushReadingStats()
        let team = try await pullTeamChanges()
        return (pull, push, team)
    }

    // MARK: - Own Feed Pull (§7.2, §9)

    static let baselineIncompleteKey = "vreader.updateCenter.baselineIncomplete"

    @discardableResult
    func pullChanges() async throws -> ShpindexPullSummary {
        var summary = ShpindexPullSummary()
        var state = try await store.fetchInkSyncState()
        var cursor = state.syncCursor
        // The first sync (no cursor yet) baselines silently, across every page and any
        // interruption: the flag stays set until the feed completes (task 0219).
        let flagKey = Self.baselineIncompleteKey
        let owner = state.ownerKey ?? ""
        if cursor == nil { UserDefaults.standard.set(owner, forKey: flagKey) }
        let isBaseline = UserDefaults.standard.string(forKey: flagKey) == owner

        while true {
            let response: ShpindexSyncChangesResponse
            do {
                response = try await fetchSyncChangesPage(cursor: cursor)
            } catch ShpindexSyncError.cursorExpired(let reason) {
                summary.recoveryReason = reason
                try await handleOwnFeedCursorExpired(reason: reason, storedTenantId: state.tenantId)
                // A recovery that rebuilt the own feed completes the baseline too; a failed one
                // threw above and keeps the marker (task 0219).
                if reason != .teamChanged { UserDefaults.standard.removeObject(forKey: flagKey) }
                return summary
            }

            summary.pagesFetched += 1
            var batch = try parseOwnFeedPage(response)
            batch.recordsUpdates = !isBaseline
            batch.ownDeviceId = ownDeviceId
            batch.ownUserId = ownUserId
            summary.inkUpsertsApplied += batch.inkUpserts.count
            summary.tombstonesApplied += batch.annotationTombstones.count
            for row in batch.annotations { summary.annotations.add(row.kind, deleted: row.deleted) }
            // Task 0137: the pref rows are saved before the store commits the cursor.
            // A crash in between re-pulls the page (rows apply idempotently by rev)
            // instead of skipping those pref changes forever.
            if let prefs, await !prefs.receiveFeed(batch.prefs, epoch: response.epoch) {
                throw CocoaError(.fileWriteUnknown)
            }
            // Task 0180: book states too (they apply idempotently by rev).
            try await readingStats?.applyFeed(
                batch.bookStates,
                context: ReadingStatsServerContext(tenant: response.tenantId, epoch: response.epoch)
            )
            try await store.applyIncrementalSyncPull(batch)

            cursor = response.cursor
            state = try await store.fetchInkSyncState()
            if !response.hasMore {
                break
            }
        }
        UserDefaults.standard.removeObject(forKey: flagKey)
        // Task 0180: rows held from another epoch are reconciled once the feed is complete.
        try await readingStats?.feedCompleted()
        if summary.annotations.total > 0 {
            logger.notice("Annotation pull: \(summary.annotations.logDescription, privacy: .public)")
        }
        return summary
    }

    // MARK: - Push Outbox (§7.3, §8)

    /// Selects the largest prefix of `ops` bounded by both `maxCount` and `maxBytes`
    /// encoded JSON request size (always including at least 1 op when `ops` is non-empty
    /// so a single op never deadlocks the outbox).
    static func selectPushBatch(
        from ops: [InkOutboxOpRecord],
        epoch: String?,
        maxCount: Int,
        maxBytes: Int,
        encoder: JSONEncoder
    ) throws -> (batch: [InkOutboxOpRecord], bodyData: Data) {
        let countLimit = max(1, maxCount)
        let byteLimit = max(1, maxBytes)
        let emptyEnvelopeBytes = try encoder.encode(ShpindexPushRequest(epoch: epoch, ops: [])).count

        var selected: [InkOutboxOpRecord] = []
        var wireOps: [ShpindexPushOp] = []
        var runningBytes = emptyEnvelopeBytes

        for op in ops.prefix(countLimit) {
            let wireOp = ShpindexPushOp.from(outboxOp: op)
            let opBytes = try encoder.encode(wireOp).count
            let separatorBytes = selected.isEmpty ? 0 : 1
            let projectedBytes = runningBytes + separatorBytes + opBytes

            if !selected.isEmpty && projectedBytes > byteLimit {
                break
            }
            selected.append(op)
            wireOps.append(wireOp)
            runningBytes = projectedBytes
        }

        var bodyData = try encoder.encode(ShpindexPushRequest(epoch: epoch, ops: wireOps))
        while bodyData.count > byteLimit && selected.count > 1 {
            selected.removeLast()
            wireOps.removeLast()
            bodyData = try encoder.encode(ShpindexPushRequest(epoch: epoch, ops: wireOps))
        }
        return (selected, bodyData)
    }

    @discardableResult
    func pushOutbox(allowRecovery: Bool = true) async throws -> ShpindexPushSummary {
        var summary = ShpindexPushSummary()
        var retryDeferredOpIds = Set<UUID>()
        let encoder = compactEncoder()

        while true {
            let allOps = try await store.fetchPendingInkOutboxOps()
            let candidateOps = allOps.filter { !retryDeferredOpIds.contains($0.opId) }
            guard !candidateOps.isEmpty else { return summary }

            let state = try await store.fetchInkSyncState()
            let (batch, bodyData) = try Self.selectPushBatch(
                from: candidateOps,
                epoch: state.syncEpoch,
                maxCount: maxPushBatchSize,
                maxBytes: maxPushRequestBytes,
                encoder: encoder
            )
            guard !batch.isEmpty else { return summary }

            let url = try buildURL(path: "/v1/sync/push")
            let req = ShpindexHTTPRequest(
                method: "POST",
                url: url,
                headers: authHeaders(contentType: "application/json"),
                body: bodyData
            )
            let httpResponse = try await transport.send(req)

            if httpResponse.statusCode == 410 {
                let reason = parseCursorExpiredReason(from: httpResponse.body) ?? .epochChanged
                guard allowRecovery else {
                    throw ShpindexSyncError.recoveryLoopExceeded
                }
                let switchedTenant = try await recoverFromEpochChanged(storedTenantId: state.tenantId)
                summary.triggeredEpochRecovery = true
                summary.triggeredTenantAndEpochRecovery = switchedTenant
                if reason == .tenantAndEpochChanged {
                    summary.triggeredTenantAndEpochRecovery = true
                }
                // Retry pushing the rebuilt outbox once after recovery.
                let rebuiltOps = try await store.fetchPendingInkOutboxOps()
                if !rebuiltOps.isEmpty {
                    let retrySummary = try await pushOutbox(allowRecovery: false)
                    summary.appliedCount += retrySummary.appliedCount
                    summary.mergedCount += retrySummary.mergedCount
                    summary.conflictAdoptedCount += retrySummary.conflictAdoptedCount
                    summary.goneDeletedCount += retrySummary.goneDeletedCount
                    summary.rejectedClearedCount += retrySummary.rejectedClearedCount
                    summary.retryKeptCount += retrySummary.retryKeptCount
                }
                return summary
            }

            try validateOKResponse(httpResponse)
            let decoded: ShpindexPushResponse
            do {
                decoded = try JSONDecoder().decode(ShpindexPushResponse.self, from: httpResponse.body)
            } catch {
                throw ShpindexSyncError.decodingError(error.localizedDescription)
            }

            let opById: [String: InkOutboxOpRecord] = Dictionary(
                uniqueKeysWithValues: batch.map { ($0.opId.uuidString.lowercased(), $0) }
            )
            var progressedCount = 0

            for result in decoded.results {
                guard let opIdString = result.opId?.lowercased(),
                      let op = opById[opIdString] else {
                    continue
                }
                switch result.status {
                case "applied":
                    try await store.applyPushApplied(
                        opId: op.opId,
                        annotationId: op.annotationId,
                        newRev: result.rev ?? op.baseRev,
                        resolvedBookId: result.bookId
                    )
                    summary.appliedCount += 1
                    progressedCount += 1

                case "merged":
                    if let entity = try result.entity?.toInkAnnotationRecord() {
                        try await store.applyPushAdoptEntity(opId: op.opId, entity: entity)
                    } else {
                        try await store.applyPushApplied(
                            opId: op.opId,
                            annotationId: op.annotationId,
                            newRev: result.rev ?? op.baseRev,
                            resolvedBookId: result.bookId
                        )
                    }
                    summary.mergedCount += 1
                    progressedCount += 1

                case "conflict":
                    // §7.3 & §8: for `ink`, conflicts are whole-record — adopt the unchanged server entity.
                    if let entity = try result.entity?.toInkAnnotationRecord() {
                        try await store.applyPushAdoptEntity(opId: op.opId, entity: entity)
                    } else {
                        try await store.clearRejectedOutboxOp(opId: op.opId)
                    }
                    summary.conflictAdoptedCount += 1
                    progressedCount += 1

                case "gone":
                    // §7.3 & §8: target is tombstoned or cross-tenant — delete locally & clear op.
                    try await store.applyPushGone(opId: op.opId, annotationId: op.annotationId)
                    summary.goneDeletedCount += 1
                    progressedCount += 1

                case "rejected":
                    logger.warning(
                        "Ink push op \(opIdString, privacy: .public) rejected: \(result.error?.errorCode ?? "unknown", privacy: .public)"
                    )
                    try await store.clearRejectedOutboxOp(opId: op.opId)
                    summary.rejectedClearedCount += 1
                    progressedCount += 1

                case "retry":
                    // §7.3: keep op in outbox and retry in a later sync pass (e.g. `book_not_found`).
                    retryDeferredOpIds.insert(op.opId)
                    summary.retryKeptCount += 1
                    progressedCount += 1

                default:
                    logger.warning("Unknown push result status: \(result.status, privacy: .public)")
                }
            }

            // Guard against a malformed server response that drops results for all sent ops.
            if progressedCount == 0 {
                return summary
            }
        }
    }

    /// `pushOutbox()` with one Copy Logs line per attempt: what was sent and how the
    /// server answered, why nothing was sent, or the error (task 92).
    private func pushOutboxLogged() async throws -> ShpindexPushSummary {
        let pending = try await store.fetchPendingInkOutboxOps().count
        guard pending > 0 else {
            logger.notice("Ink push: skipped, ink outbox empty")
            return ShpindexPushSummary()
        }
        do {
            let push = try await pushOutbox()
            logger.notice(
                "Ink push: pending \(pending, privacy: .public), applied \(push.appliedCount, privacy: .public), merged \(push.mergedCount, privacy: .public), conflict \(push.conflictAdoptedCount, privacy: .public), gone \(push.goneDeletedCount, privacy: .public), rejected \(push.rejectedClearedCount, privacy: .public), retry \(push.retryKeptCount, privacy: .public), epoch recovery \(push.triggeredEpochRecovery, privacy: .public)"
            )
            return push
        } catch {
            logger.error(
                "Ink push failed: pending \(pending, privacy: .public), error \(error.shpindexLogSummary, privacy: .public)"
            )
            throw error
        }
    }

    // MARK: - Position Push (task 92, §7.3, §8, §16.5)

    /// Most requests one position push pass sends (byte-cap follow-ups included).
    static let maxPositionPushRounds = 20

    struct PositionBatch {
        var selected: [ShpindexPositionPushOp] = []
        /// Ops that cannot fit `maxBytes` even alone; never sent.
        var oversized: [ShpindexPositionPushOp] = []
        var body = Data()
        /// The request envelope (epoch) alone exceeds `maxBytes`: nothing can be sent.
        var envelopeTooLarge = false
    }

    /// The longest prefix of `ops` whose encoded request fits `maxBytes`. An op that
    /// cannot fit alone is set aside as oversized instead of being sent.
    static func selectPositionBatch(
        from ops: [ShpindexPositionPushOp], epoch: String?, maxBytes: Int, encoder: JSONEncoder
    ) throws -> PositionBatch {
        let limit = max(1, maxBytes)
        var batch = PositionBatch()
        let envelope = try encoder.encode(ShpindexPositionPushRequest(epoch: epoch, ops: [])).count
        if envelope > limit { batch.envelopeTooLarge = true; return batch }
        var running = envelope
        var full = false
        for op in ops {
            let size = try encoder.encode(op).count
            if envelope + size > limit { batch.oversized.append(op); continue }
            if full { continue }
            let projected = running + size + (batch.selected.isEmpty ? 0 : 1)
            if projected > limit { full = true; continue }
            batch.selected.append(op)
            running = projected
        }
        batch.body = try encoder.encode(ShpindexPositionPushRequest(epoch: epoch, ops: batch.selected))
        if batch.body.count > limit {
            // Encoding overhead the estimate missed: trim until it fits.
            while batch.body.count > limit, !batch.selected.isEmpty {
                batch.selected.removeLast()
                batch.body = try encoder.encode(ShpindexPositionPushRequest(epoch: epoch, ops: batch.selected))
            }
        }
        return batch
    }

    /// Pushes pending reading positions. Each op is marked sent before the request
    /// (§16.2). Results: `applied` moves the baseline; `conflict` keeps the local
    /// position and records the server one as an offer; `gone`/`rejected` drop the
    /// op; `retry` re-queues it for the next sync. A pass sends at most
    /// `maxPositionPushRounds` byte-capped requests; ops the server answered with
    /// `retry` (or did not answer) are not re-sent within the pass.
    @discardableResult
    func pushPositions(allowRecovery: Bool = true) async throws -> ShpindexPositionPushSummary {
        var summary = ShpindexPositionPushSummary()
        guard let positions = store as? any ShpindexPositionPersisting else { return summary }
        var recoveryAllowed = allowRecovery
        var deferred = Set<UUID>()
        var rounds = 0

        while rounds < Self.maxPositionPushRounds {
            rounds += 1
            let claimed = try await positions.claimPositionOpsForPush()
            // A full claim may leave ops behind it: the pass goes on to them (task 0172).
            let claimWasFull = claimed.count >= ShpindexPositionClaim.maxOps
            let records = claimed.filter { !deferred.contains($0.opId) }
            let byOpId = Dictionary(
                records.map { ($0.opId.uuidString.lowercased(), $0) }, uniquingKeysWith: { first, _ in first }
            )
            let allOps = records.compactMap(ShpindexPositionPushOp.init)
            if allOps.count < records.count {
                logger.error("Position push: \(records.count - allOps.count, privacy: .public) ops could not be encoded")
            }
            guard !allOps.isEmpty else {
                if rounds == 1 {
                    logger.notice("Position push: skipped, nothing pending")
                    return summary
                }
                break   // everything left was sent this pass: log the summary below
            }
            let state = try await store.fetchInkSyncState()
            // Task 0145: bound the request body (4 MiB default).
            let batch = try Self.selectPositionBatch(
                from: allOps, epoch: state.syncEpoch, maxBytes: maxPushRequestBytes, encoder: compactEncoder()
            )
            if batch.envelopeTooLarge {
                logger.error("Position push: request envelope exceeds the byte cap, nothing sent")
                return summary
            }
            for op in batch.oversized {
                guard let record = byOpId[op.opId] else { continue }
                logger.error("Position push: op \(op.opId, privacy: .public) exceeds the byte cap, dropped")
                try await positions.dropPositionOp(opId: record.opId, bookId: record.bookId, gone: false)
                summary.rejected += 1
            }
            guard !batch.selected.isEmpty else { return summary }
            let ops = batch.selected
            summary.sent += ops.count
            await positions.markPositionOpsAttempted(opIds: ops.compactMap { byOpId[$0.opId]?.opId })

            let request = ShpindexHTTPRequest(
                method: "POST", url: try buildURL(path: "/v1/sync/push"),
                headers: authHeaders(contentType: "application/json"), body: batch.body
            )
            let response: ShpindexHTTPResponse
            do {
                response = try await transport.send(request)
                if response.statusCode == 410 {
                    guard recoveryAllowed else { throw ShpindexSyncError.recoveryLoopExceeded }
                    recoveryAllowed = false
                    logger.notice("Position push: 410, rebuilding after epoch change")
                    _ = try await recoverFromEpochChanged(storedTenantId: state.tenantId)
                    continue
                }
                try validateOKResponse(response)
            } catch {
                logger.error("Position push failed: sent \(ops.count, privacy: .public), error \(error.shpindexLogSummary, privacy: .public)")
                throw error
            }
            let decoded: ShpindexPushResponse
            do {
                decoded = try JSONDecoder().decode(ShpindexPushResponse.self, from: response.body)
            } catch {
                logger.error("Position push: undecodable response")
                throw ShpindexSyncError.decodingError(error.localizedDescription)
            }

            var finished = Set<UUID>()
            for result in decoded.results {
                guard let key = result.opId?.lowercased(), let record = byOpId[key] else { continue }
                switch result.status {
                case "applied", "merged":
                    try await positions.applyPositionPushApplied(
                        opId: record.opId, bookId: record.bookId, rev: result.rev ?? record.baseRev
                    )
                    summary.applied += 1
                    finished.insert(record.opId)
                case "conflict":
                    try await positions.applyPositionPushConflict(
                        opId: record.opId, bookId: record.bookId, server: result.entity?.toPositionRecord()
                    )
                    summary.conflict += 1
                    finished.insert(record.opId)
                case "gone":
                    try await positions.dropPositionOp(opId: record.opId, bookId: record.bookId, gone: true)
                    summary.gone += 1
                    finished.insert(record.opId)
                case "rejected":
                    let code = result.error?.errorCode ?? "unknown"
                    logger.error("Position push op \(key, privacy: .public) rejected: \(code, privacy: .public)")
                    try await positions.dropPositionOp(opId: record.opId, bookId: record.bookId, gone: false)
                    summary.rejected += 1
                    finished.insert(record.opId)
                default:
                    // `retry` (e.g. book_not_found) or unknown: retry with the same op id next sync (§16.2).
                    summary.retry += 1
                }
            }
            // Sent but not finished (retry, unknown or unanswered): not re-sent this pass.
            for op in ops {
                if let record = byOpId[op.opId], !finished.contains(record.opId) { deferred.insert(record.opId) }
            }
            // Nothing cut by the cap and nothing left behind the claim: done.
            if ops.count == allOps.count - batch.oversized.count && !claimWasFull { break }
        }
        logger.notice(
            "Position push: sent \(summary.sent, privacy: .public), applied \(summary.applied, privacy: .public), conflict \(summary.conflict, privacy: .public), gone \(summary.gone, privacy: .public), rejected \(summary.rejected, privacy: .public), retry \(summary.retry, privacy: .public)"
        )
        return summary
    }

    // MARK: - Teammate Feed Pull & Snapshot Replacement (§7.4)

    @discardableResult
    func pullTeamChanges() async throws -> ShpindexTeamPullSummary {
        var summary = ShpindexTeamPullSummary()
        let state = try await store.fetchInkSyncState()
        var cursor = state.teamCursor
        // Like the own feed: the first team sync baselines silently, across every page and
        // any interruption, so joining a team never floods the update center (task 0236).
        let flagKey = Self.teamBaselineIncompleteKey
        let owner = state.ownerKey ?? ""
        if cursor == nil { UserDefaults.standard.set(owner, forKey: flagKey) }
        let isBaseline = UserDefaults.standard.string(forKey: flagKey) == owner
        // The newest server time seen in earlier pulls. What was created after it is new.
        let markKey = Self.teamMarkKeyPrefix + owner
        var startMark = (UserDefaults.standard.object(forKey: markKey) as? Double).map(Date.init(timeIntervalSince1970:))
        var markSource = startMark == nil ? "none" : "stored"
        // Task 0238: an established feed with no mark is the first pull after updating from a
        // build without one. That pull carries every teammate note made since this device last
        // synced, so the last sync (less a clock-skew margin) is the mark. Without a last sync
        // this pull only sets the mark, as before.
        if startMark == nil, !isBaseline, let previousSyncAt {
            startMark = previousSyncAt.addingTimeInterval(-Self.previousSyncSkew)
            markSource = "lastSync"
        }
        var newestSeen = startMark
        let teammatesOn = UpdateCategory.teammates.isEnabled()
        var annotationRows = 0
        var signalCount = 0

        while true {
            let response: ShpindexTeamChangesResponse
            do {
                response = try await fetchTeamChangesPage(cursor: cursor)
            } catch ShpindexSyncError.cursorExpired {
                let snapshotPages = try await resyncTeamSnapshot()
                UserDefaults.standard.removeObject(forKey: flagKey)
                summary.pagesFetched += snapshotPages
                summary.performedSnapshotReplacement = true
                return summary
            }

            summary.pagesFetched += 1
            let events = try response.changes.compactMap { try $0.toTeamEvent() }
            summary.eventsApplied += events.count
            var batch = TeamInkChangeBatch(
                events: events,
                cursor: response.cursor,
                headRev: response.headRev
            )
            annotationRows += response.changes.count(where: { $0.annotationServerTime != nil })
            if !isBaseline, let startMark, teammatesOn {
                batch.noteSignals = response.changes.compactMap {
                    $0.toNoteSignal(ownUserId: ownUserId, since: startMark)
                }
                signalCount += batch.noteSignals.count
                if !batch.noteSignals.isEmpty {
                    batch.recordsUpdates = true
                    batch.memberNames = await fetchTeamMemberNames()
                }
            }
            try await store.applyIncrementalTeamPull(batch)
            if let pageNewest = response.changes.compactMap(\.annotationServerTime).max() {
                newestSeen = max(newestSeen ?? pageNewest, pageNewest)
            }
            if let newestSeen { UserDefaults.standard.set(newestSeen.timeIntervalSince1970, forKey: markKey) }
            cursor = response.cursor
            if !response.hasMore {
                break
            }
        }
        // A feed with no annotations yet leaves no mark; start one from this device's clock
        // (a minute back) so the first teammate note is not swallowed as "the baseline".
        if newestSeen == nil {
            UserDefaults.standard.set(Date().addingTimeInterval(-60).timeIntervalSince1970, forKey: markKey)
        }
        UserDefaults.standard.removeObject(forKey: flagKey)
        // Task 0238: one line per pull (uploaded with diagnostics), so a teammate note that
        // never reaches the update center shows which gate held it: baseline, no mark,
        // category off, or nothing newer than the mark.
        let silentBecause = isBaseline ? "baseline" : startMark == nil ? "noMark" : !teammatesOn ? "categoryOff" : "-"
        logger.notice(
            "Team pull: pages \(summary.pagesFetched, privacy: .public), annotation rows \(annotationRows, privacy: .public), new \(signalCount, privacy: .public), mark \(markSource, privacy: .public) \(startMark.map(ShpindexWireDate.format) ?? "-", privacy: .public), silent \(silentBecause, privacy: .public)"
        )
        return summary
    }

    /// Margin for the device clock (last sync) against the server clock (`created_at`).
    static let previousSyncSkew: TimeInterval = 300
    static let teamMarkKeyPrefix = "vreader.updateCenter.teamAnnotationMark."
    static let teamBaselineIncompleteKey = "vreader.updateCenter.teamBaselineIncomplete"

    /// Teammate names for the update-center wording (`GET /v1/team`). Best effort: any
    /// failure gives an empty map and the entry says "A teammate".
    private func fetchTeamMemberNames() async -> [String: String] {
        guard let url = try? buildURL(path: "/v1/team"),
              let response = try? await transport.send(ShpindexHTTPRequest(method: "GET", url: url, headers: authHeaders())),
              response.statusCode == 200, response.body.count <= 1_048_576,
              let members = ShpindexTeamWire.members(from: response.body) else { return [:] }
        var names: [String: String] = [:]
        for member in members {
            if let name = member.username { names[member.id.lowercased()] = name }
        }
        return names
    }

    /// Full teammate snapshot replacement (§7.4): pulls without cursor, follows
    /// `ts:` cursors until `has_more == false`, staging live rows, tombstones,
    /// and member evictions in order, then atomically replaces local teammate ink.
    @discardableResult
    func resyncTeamSnapshot() async throws -> Int {
        var cursor: String? = nil
        var staged: [String: TeammateInkAnnotationRecord] = [:]
        var pagesFetched = 0
        var finalCursor = ""
        var finalHeadRev: Int64 = 0

        while true {
            let response = try await fetchTeamChangesPage(cursor: cursor)
            pagesFetched += 1
            for item in response.changes {
                guard let event = try item.toTeamEvent() else { continue }
                switch event {
                case .upsert(let record):
                    staged[record.id] = record
                case .deleteAnnotation(let userId, let annotationId):
                    let key = TeammateInkAnnotation.makeCompositeKey(userId: userId, annotationId: annotationId)
                    staged.removeValue(forKey: key)
                case .evictMember(let userId):
                    staged = staged.filter { $0.value.userId != userId }
                }
            }
            cursor = response.cursor
            finalCursor = response.cursor
            finalHeadRev = response.headRev
            if !response.hasMore {
                break
            }
        }

        let sortedRecords = staged.values.sorted { $0.rev < $1.rev }
        try await store.replaceTeammateInkSnapshot(
            records: sortedRecords,
            cursor: finalCursor,
            headRev: finalHeadRev
        )
        return pagesFetched
    }

    // MARK: - §9 Snapshot Recovery Flows

    private func handleOwnFeedCursorExpired(
        reason: ShpindexCursorExpiredReason,
        storedTenantId: String?
    ) async throws {
        switch reason {
        case .pruned:
            let snapshot = try await pullFullOwnSnapshot()
            try await prefsSnapshot(snapshot, epochChanged: false)
            try await readingStatsSnapshot(snapshot, recovery: .pruned)
            try await store.applyPrunedSnapshotResync(snapshot)

        case .tenantChanged:
            let snapshot = try await pullFullOwnSnapshot()
            try await prefsSnapshot(snapshot, epochChanged: false)
            try await readingStatsSnapshot(snapshot, recovery: .tenantChanged)
            try await store.applyTenantChangedSnapshotResync(snapshot)
            _ = try await resyncTeamSnapshot()

        case .epochChanged:
            _ = try await recoverFromEpochChanged(storedTenantId: storedTenantId)

        case .tenantAndEpochChanged:
            let snapshot = try await pullFullOwnSnapshot()
            try await prefsSnapshot(snapshot, epochChanged: true)
            try await readingStatsSnapshot(snapshot, recovery: .tenantChanged)
            try await store.applyTenantAndEpochChangedSnapshotResync(snapshot)
            _ = try await resyncTeamSnapshot()

        case .teamChanged:
            _ = try await resyncTeamSnapshot()
        }
    }

    /// Returns `true` when combined `tenant_and_epoch_changed` recovery ran.
    func recoverFromEpochChanged(storedTenantId: String?) async throws -> Bool {
        let snapshot = try await pullFullOwnSnapshot()
        // §7.2, §7.3, §9: if client had a stored tenant_id differing from snapshot.tenantId,
        // run combined tenant_and_epoch_changed recovery so old-tenant books/ink are never re-uploaded.
        if let stored = storedTenantId, !stored.isEmpty, stored != snapshot.tenantId {
            try await prefsSnapshot(snapshot, epochChanged: true)
            try await readingStatsSnapshot(snapshot, recovery: .tenantChanged)
            try await store.applyTenantAndEpochChangedSnapshotResync(snapshot)
            _ = try await resyncTeamSnapshot()
            return true
        }
        try await prefsSnapshot(snapshot, epochChanged: true)
        try await readingStatsSnapshot(snapshot, recovery: .epochChanged)
        try await store.applyEpochChangedSnapshotResync(snapshot)
        return false
    }

    /// §23.7: every full resync snapshot carries all live preferences. Called before
    /// the store commits the snapshot's cursor, so a crash in between redoes the
    /// resync rather than losing the pref rows (task 0137).
    private func prefsSnapshot(_ snapshot: InkPullChangeBatch, epochChanged: Bool) async throws {
        guard let prefs else { return }
        guard await prefs.receiveSnapshot(snapshot.prefs, epoch: snapshot.epoch, epochChanged: epochChanged) else {
            throw CocoaError(.fileWriteUnknown)  // not durable: leave the cursor alone, retry
        }
    }

    private func pullFullOwnSnapshot() async throws -> InkPullChangeBatch {
        var cursor: String? = nil
        var allBooks: [ShpindexBookRecord] = []
        var allInkById: [UUID: InkAnnotationRecord] = [:]
        var allTombstones: [(id: UUID, bookId: String?, rev: Int64)] = []
        var allPositions: [String: ShpindexPulledPosition] = [:]
        var allAnnotations: [UUID: ShpindexPulledAnnotation] = [:]
        var allUnparsed: Set<UUID> = []
        var allPrefs: [ShpindexPrefEntryID: ShpindexPulledPref] = [:]
        var allBookStates: [String: ReadingStatsBookStateRow] = [:]
        var finalCursor = ""
        var finalEpoch = ""
        var finalTenantId = ""
        var finalHeadRev: Int64 = 0

        while true {
            let response = try await fetchSyncChangesPage(cursor: cursor)
            let page = try parseOwnFeedPage(response)
            allBooks.append(contentsOf: page.books)
            for ink in page.inkUpserts {
                allInkById[ink.id] = ink
            }
            for tomb in page.annotationTombstones {
                allInkById.removeValue(forKey: tomb.id)
                allTombstones.append(tomb)
            }
            for position in page.positions {
                allPositions[position.bookId] = position
            }
            for annotation in page.annotations {
                allAnnotations[annotation.id] = annotation
            }
            allUnparsed.formUnion(page.unparsedAnnotationIds)
            for pref in page.prefs where pref.rev >= (allPrefs[pref.id]?.rev ?? 0) {
                allPrefs[pref.id] = pref
            }
            for row in page.bookStates where row.rev >= (allBookStates[row.bookId]?.rev ?? 0) {
                allBookStates[row.bookId] = row
            }
            cursor = response.cursor
            finalCursor = response.cursor
            finalEpoch = response.epoch
            finalTenantId = response.tenantId
            finalHeadRev = response.headRev
            if !response.hasMore {
                break
            }
        }

        return InkPullChangeBatch(
            books: allBooks,
            inkUpserts: Array(allInkById.values),
            annotationTombstones: allTombstones,
            cursor: finalCursor,
            epoch: finalEpoch,
            tenantId: finalTenantId,
            headRev: finalHeadRev,
            positions: Array(allPositions.values),
            annotations: allAnnotations.values.sorted { $0.rev < $1.rev },
            unparsedAnnotationIds: allUnparsed.subtracting(allAnnotations.keys),
            prefs: allPrefs.values.filter { !$0.deleted }.sorted { $0.rev < $1.rev },
            // Tombstones kept: §9 never rebuilds a row the snapshot holds a tombstone for.
            bookStates: allBookStates.values.sorted { $0.rev < $1.rev }
        )
    }

    // MARK: - Low-Level HTTP Helpers

    private func fetchSyncChangesPage(cursor: String?) async throws -> ShpindexSyncChangesResponse {
        var query: [URLQueryItem] = [URLQueryItem(name: "limit", value: String(pageLimit))]
        if let cursor, !cursor.isEmpty {
            query.append(URLQueryItem(name: "cursor", value: cursor))
        }
        let url = try buildURL(path: "/v1/sync/changes", queryItems: query)
        let req = ShpindexHTTPRequest(method: "GET", url: url, headers: authHeaders())
        let response = try await transport.send(req)
        if response.statusCode == 410 {
            let reason = parseCursorExpiredReason(from: response.body) ?? .pruned
            throw ShpindexSyncError.cursorExpired(reason)
        }
        try validateOKResponse(response)
        do {
            return try JSONDecoder().decode(ShpindexSyncChangesResponse.self, from: response.body)
        } catch {
            throw ShpindexSyncError.decodingError(error.localizedDescription)
        }
    }

    private func fetchTeamChangesPage(cursor: String?) async throws -> ShpindexTeamChangesResponse {
        var query: [URLQueryItem] = [URLQueryItem(name: "limit", value: String(pageLimit))]
        if let cursor, !cursor.isEmpty {
            query.append(URLQueryItem(name: "cursor", value: cursor))
        }
        let url = try buildURL(path: "/v1/team/changes", queryItems: query)
        let req = ShpindexHTTPRequest(method: "GET", url: url, headers: authHeaders())
        let response = try await transport.send(req)
        if response.statusCode == 410 {
            let reason = parseCursorExpiredReason(from: response.body) ?? .teamChanged
            throw ShpindexSyncError.cursorExpired(reason)
        }
        try validateOKResponse(response)
        do {
            return try JSONDecoder().decode(ShpindexTeamChangesResponse.self, from: response.body)
        } catch {
            throw ShpindexSyncError.decodingError(error.localizedDescription)
        }
    }

    private func parseOwnFeedPage(_ response: ShpindexSyncChangesResponse) throws -> InkPullChangeBatch {
        var books: [ShpindexBookRecord] = []
        var upserts: [InkAnnotationRecord] = []
        var tombstones: [(id: UUID, bookId: String?, rev: Int64)] = []
        var positions: [ShpindexPulledPosition] = []
        var annotations: [ShpindexPulledAnnotation] = []
        var unparsed: Set<UUID> = []
        var prefs: [ShpindexPulledPref] = []
        var bookStates: [ReadingStatsBookStateRow] = []
        for change in response.changes {
            if let pref = change.toPulledPref() {
                prefs.append(pref)
                continue
            }
            if let state = change.toReadingStatsBookState() {
                bookStates.append(state)
                continue
            }
            if let annotation = change.toPulledAnnotation() {
                annotations.append(annotation)
            } else if change.type == "annotation", !change.deleted, let id = UUID(uuidString: change.id) {
                unparsed.insert(id)
            }
            if change.type == "position" {
                if let position = change.toPositionRecord() { positions.append(position) }
            } else if let book = change.toBookRecord() {
                books.append(book)
            } else if let tombstone = change.toAnnotationTombstone() {
                tombstones.append(tombstone)
            } else if let ink = try change.toInkAnnotationRecord() {
                upserts.append(ink)
            }
        }
        return InkPullChangeBatch(
            books: books,
            inkUpserts: upserts,
            annotationTombstones: tombstones,
            cursor: response.cursor,
            epoch: response.epoch,
            tenantId: response.tenantId,
            headRev: response.headRev,
            positions: positions,
            annotations: annotations,
            unparsedAnnotationIds: unparsed,
            prefs: prefs,
            bookStates: bookStates
        )
    }

    private func parseCursorExpiredReason(from body: Data) -> ShpindexCursorExpiredReason? {
        guard let problem = try? JSONDecoder().decode(ShpindexProblemBody.self, from: body),
              let reasonStr = problem.reason else {
            return nil
        }
        return ShpindexCursorExpiredReason(rawValue: reasonStr)
    }

    func validateOKResponse(_ response: ShpindexHTTPResponse) throws {
        if response.statusCode == 401 {
            throw ShpindexSyncError.unauthorized
        }
        guard (200..<300).contains(response.statusCode) else {
            let problem = try? JSONDecoder().decode(ShpindexProblemBody.self, from: response.body)
            let msg = problem?.detail ?? problem?.message ?? problem?.errorCode ?? "HTTP \(response.statusCode)"
            throw response.failure(message: msg)
        }
    }

    func buildURL(path: String, queryItems: [URLQueryItem] = []) throws -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw ShpindexSyncError.invalidURL(baseURL.absoluteString)
        }
        let trimmedBase = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = trimmedBase + path
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw ShpindexSyncError.invalidURL(path)
        }
        return url
    }

    func authHeaders(contentType: String? = nil) -> [String: String] {
        var headers = [
            "Authorization": "Bearer \(bearerToken)",
            "Accept": "application/json",
        ]
        if let contentType {
            headers["Content-Type"] = contentType
        }
        return headers
    }

    func compactEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = []
        return encoder
    }
}
