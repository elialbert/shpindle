// Purpose: Atomic incremental pull application, teammate privacy eviction,
// atomic teammate snapshot replacement, and §9 full-resync reconciliations
// (`pruned`, `epoch_changed`, `tenant_changed`, `tenant_and_epoch_changed`)
// on `PersistenceActor` (task 0023 §4, sync-protocol.md §7.2, §7.4, §9).
//
// @coordinates-with: PersistenceActor+Ink.swift, InkAnnotation.swift,
//   InkRecords.swift, ShpindexInkSyncClient.swift

import Foundation
import SwiftData

extension PersistenceActor {

    // MARK: - Incremental Pulls

    func applyIncrementalSyncPull(_ batch: InkPullChangeBatch) async throws {
        let context = ModelContext(modelContainer)
        var drafts: [UpdateDraft] = []
        if batch.recordsUpdates { drafts += newSharedBookDrafts(batch.books, ownUserId: batch.ownUserId, in: context) }
        upsertSyncedBooks(batch.books, in: context)

        let pendingOutbox = try context.fetch(FetchDescriptor<InkSyncOutboxEntry>())
        let pendingAnnotationIds = Set(pendingOutbox.map(\.annotationId))

        // One fetch per batch, not per row (task 0142).
        let inkLookup = try InkPullLookup(inkIds: batch.inkUpserts.map(\.id), in: context)
        for ink in batch.inkUpserts {
            if pendingAnnotationIds.contains(ink.id) {
                if let existing = inkLookup.inkRow(ink.id) {
                    // Preserve pending local values/deletions over server echoes & updates;
                    // track the server baseline separately (finding #5).
                    recordServerBaseline(
                        for: existing,
                        from: ink,
                        forceBaselineRev: false,
                        tenantId: batch.tenantId,
                        lookup: inkLookup,
                        in: context
                    )
                    continue
                }
            }
            try upsertServerInkAnnotation(ink, in: context, forceOverwrite: false, tenantId: batch.tenantId, lookup: inkLookup)
        }

        let tombstoneInk = try inkRows(ids: batch.annotationTombstones.map(\.id), in: context)
        for tombstone in batch.annotationTombstones {
            let targetId = tombstone.id
            if let existing = tombstoneInk[targetId]?.first {
                existing.hasSynced = true
                if !batch.tenantId.isEmpty {
                    existing.syncedTenantId = batch.tenantId
                }
                let knownBaselineRev = max(existing.rev, existing.serverBaselineRev)
                if knownBaselineRev <= tombstone.rev {
                    existing.serverBaselineRev = tombstone.rev
                    existing.serverBaselineDeleted = true
                    if !pendingAnnotationIds.contains(targetId) {
                        existing.tombstoned = true
                        existing.rev = tombstone.rev
                        existing.strokesData = Data()
                        existing.updatedAt = Date()
                    } else if existing.tombstoned {
                        existing.rev = max(existing.rev, tombstone.rev)
                    }
                }
            }
        }

        let positionOutcome = try applyPulledPositions(batch.positions, snapshot: false, in: context)
        let annotationLookup = try ShpindexAnnotationBatchLookup(ids: batch.annotations.map(\.id), in: context)
        let annotationsChanged = try applyPulledAnnotations(
            batch.annotations, snapshot: false, in: context, lookup: annotationLookup
        )
        if batch.recordsUpdates {
            drafts += movedDrafts(
                positions: positionOutcome.moved, highlightBookIds: annotationLookup.changedServerBookIds,
                ownDeviceId: batch.ownDeviceId
            )
        }

        let state = try fetchOrCreateSyncState(in: context)
        state.syncCursor = batch.cursor
        state.syncEpoch = batch.epoch
        state.tenantId = batch.tenantId
        state.headRev = max(state.headRev, batch.headRev)

        try context.save()
        postAnnotationsDidChange()
        if annotationsChanged { postPulledAnnotationChanges() }
        // After the pull commits; recording can never fail the sync (task 0219).
        if !drafts.isEmpty { recordUpdates(drafts) }
    }

    func applyIncrementalTeamPull(_ batch: TeamInkChangeBatch) async throws {
        let context = ModelContext(modelContainer)
        // Rows the page names, in one fetch per batch (task 0142). Events stay in
        // order: the lookup records each insert and delete as it is applied.
        let keys = batch.events.compactMap { event -> String? in
            switch event {
            case .upsert(let record):
                TeammateInkAnnotation.makeCompositeKey(userId: record.userId, annotationId: record.annotationId)
            case .deleteAnnotation(let userId, let annotationId):
                TeammateInkAnnotation.makeCompositeKey(userId: userId, annotationId: annotationId)
            case .evictMember:
                nil
            }
        }
        let lookup = try InkPullLookup(teammateKeys: keys, in: context)

        for event in batch.events {
            switch event {
            case .upsert(let record):
                try upsertTeammateInkRow(record, lookup: lookup, in: context)
            case .deleteAnnotation(let userId, let annotationId):
                let key = TeammateInkAnnotation.makeCompositeKey(userId: userId, annotationId: annotationId)
                if let row = lookup.teammateRow(key) {
                    context.delete(row)
                    lookup.didDeleteTeammate(key)
                }
            case .evictMember(let userId):
                // One fetch per eviction, not per row; evictions are rare.
                let pred = #Predicate<TeammateInkAnnotation> { $0.userId == userId }
                for row in try InkPullLookup.fetch(FetchDescriptor<TeammateInkAnnotation>(predicate: pred), in: context) {
                    context.delete(row)
                }
                lookup.didDeleteTeammates(userId: userId)
            }
        }

        let state = try fetchOrCreateSyncState(in: context)
        state.teamCursor = batch.cursor
        state.teamHeadRev = max(state.teamHeadRev, batch.headRev)

        try context.save()
        postAnnotationsDidChange()
        // After the pull commits; recording can never fail the sync (task 0236).
        if batch.recordsUpdates {
            let drafts = teamNoteDrafts(batch.noteSignals, names: batch.memberNames)
            if !drafts.isEmpty { recordUpdates(drafts) }
        }
    }

    // MARK: - Atomic Teammate Snapshot Replacement (§7.4)

    func replaceTeammateInkSnapshot(
        records: [TeammateInkAnnotationRecord],
        cursor: String,
        headRev: Int64
    ) async throws {
        let context = ModelContext(modelContainer)
        let existing = try context.fetch(FetchDescriptor<TeammateInkAnnotation>())
        for row in existing {
            context.delete(row)
        }
        // Every old row is deleted, so the lookup starts empty: no fetch per record.
        let lookup = try InkPullLookup(in: context)
        for record in records {
            try upsertTeammateInkRow(record, lookup: lookup, in: context)
        }
        let state = try fetchOrCreateSyncState(in: context)
        state.teamCursor = cursor
        state.teamHeadRev = headRev

        try context.save()
        postAnnotationsDidChange()
    }

    // MARK: - Full Snapshot Resyncs (§9)

    func applyPrunedSnapshotResync(_ batch: InkPullChangeBatch) async throws {
        let context = ModelContext(modelContainer)
        upsertSyncedBooks(batch.books, in: context)

        let pendingOutbox = try context.fetch(FetchDescriptor<InkSyncOutboxEntry>())
        let pendingIds = Set(pendingOutbox.map(\.annotationId))
        let seenIds = Set(batch.inkUpserts.map(\.id))

        // One fetch per batch, not per row (task 0142).
        let inkLookup = try InkPullLookup(inkIds: batch.inkUpserts.map(\.id), in: context)
        for ink in batch.inkUpserts {
            if pendingIds.contains(ink.id) {
                if let existing = inkLookup.inkRow(ink.id) {
                    recordServerBaseline(
                        for: existing,
                        from: ink,
                        forceBaselineRev: true,
                        tenantId: batch.tenantId,
                        lookup: inkLookup,
                        in: context
                    )
                    continue
                }
            }
            try upsertServerInkAnnotation(ink, in: context, forceOverwrite: true, tenantId: batch.tenantId, lookup: inkLookup)
        }

        let tombstoneInk = try inkRows(ids: batch.annotationTombstones.map(\.id), in: context)
        for tombstone in batch.annotationTombstones {
            if pendingIds.contains(tombstone.id) {
                if let existing = tombstoneInk[tombstone.id]?.first {
                    existing.serverBaselineRev = max(existing.serverBaselineRev, tombstone.rev)
                    existing.serverBaselineDeleted = true
                    existing.hasSynced = true
                    if !batch.tenantId.isEmpty {
                        existing.syncedTenantId = batch.tenantId
                    }
                }
            } else {
                try applyAuthoritativeTombstone(
                    tombstone, tenantId: batch.tenantId, existing: tombstoneInk[tombstone.id] ?? [], in: context
                )
            }
        }

        let allLocal = try context.fetch(FetchDescriptor<InkAnnotation>())
        for row in allLocal {
            // Delete synced local rows unseen in snapshot with no pending outbox ops.
            let wasSynced = row.hasSyncedProvenance
            if wasSynced && !seenIds.contains(row.annotationId) && !pendingIds.contains(row.annotationId) {
                context.delete(row)
            }
        }

        try applyPulledPositions(batch.positions, snapshot: true, in: context)
        var annotationsChanged = try applyPulledAnnotations(batch.annotations, snapshot: true, in: context)
        annotationsChanged = try sweepAnnotationsUnseen(
            in: Set(batch.annotations.map(\.id)), unparsed: batch.unparsedAnnotationIds, in: context
        ) || annotationsChanged

        let state = try fetchOrCreateSyncState(in: context)
        state.syncCursor = batch.cursor
        state.syncEpoch = batch.epoch
        state.tenantId = batch.tenantId
        state.headRev = batch.headRev

        try context.save()
        postAnnotationsDidChange()
        if annotationsChanged { postPulledAnnotationChanges() }
    }

    func applyEpochChangedSnapshotResync(_ batch: InkPullChangeBatch) async throws {
        let context = ModelContext(modelContainer)
        let priorTenantId = try currentTenantId(in: context) ?? (batch.tenantId.isEmpty ? nil : batch.tenantId)
        upsertSyncedBooks(batch.books, in: context, forceRev: true)

        let oldOutbox = try context.fetch(FetchDescriptor<InkSyncOutboxEntry>())
        let pendingByAnnotation = Dictionary(grouping: oldOutbox, by: \.annotationId)
        for entry in oldOutbox {
            context.delete(entry)
        }

        let seenIds = Set(batch.inkUpserts.map(\.id))
        let tombstonedIds = Set(batch.annotationTombstones.map(\.id))

        // One fetch per batch, not per row (task 0142).
        let inkLookup = try InkPullLookup(inkIds: batch.inkUpserts.map(\.id), in: context)
        for ink in batch.inkUpserts {
            if pendingByAnnotation[ink.id] != nil {
                if let existing = inkLookup.inkRow(ink.id) {
                    // Preserve pending local edits/deletions while rebasing rev and
                    // server baseline to the new epoch's snapshot baseline.
                    recordServerBaseline(
                        for: existing,
                        from: ink,
                        forceBaselineRev: true,
                        rebaseRev: true,
                        tenantId: batch.tenantId,
                        lookup: inkLookup,
                        in: context
                    )
                    continue
                }
            }
            try upsertServerInkAnnotation(ink, in: context, forceOverwrite: true, tenantId: batch.tenantId, lookup: inkLookup)
        }

        // Apply authoritative snapshot tombstones so restored-snapshot deletions
        // stop displaying locally (finding #8).
        let tombstoneInk = try inkRows(ids: batch.annotationTombstones.map(\.id), in: context)
        for tombstone in batch.annotationTombstones {
            try applyAuthoritativeTombstone(
                tombstone, tenantId: batch.tenantId, existing: tombstoneInk[tombstone.id] ?? [], in: context
            )
        }

        // Rebuild outbox with fresh op_ids and base_rev = 0 for local live rows
        // absent from snapshot (and not tombstoned) + seen rows with pending changes.
        let encoder = JSONEncoder()
        var seq: Int64 = 1
        let allLocal = try context.fetch(FetchDescriptor<InkAnnotation>())
        for row in allLocal {
            let hadPending = pendingByAnnotation[row.annotationId] != nil
            let isSeen = seenIds.contains(row.annotationId)
            let isTombstoned = tombstonedIds.contains(row.annotationId)

            if !isSeen && !isTombstoned {
                // Preserve prior sync/tenant provenance separately from the rebased
                // revisions so a tenant change before push still evicts old-tenant rows.
                if row.hasSyncedProvenance {
                    row.hasSynced = true
                    if row.syncedTenantId == nil, let priorTenantId {
                        row.syncedTenantId = priorTenantId
                    }
                }
                // Row is absent from the new epoch's snapshot: rebase revision to 0
                // so old-epoch revisions cannot shadow future pushes or pulls.
                row.rev = 0
                row.serverBaselineRev = 0
                row.serverBaselineDeleted = false
            }

            if row.tombstoned {
                if hadPending && isSeen && !isTombstoned {
                    let entry = InkSyncOutboxEntry(
                        opId: UUID(),
                        annotationId: row.annotationId,
                        bookId: row.bookId,
                        bookFingerprintKey: row.bookFingerprintKey,
                        fileSha256: row.fileSha256,
                        action: InkOutboxAction.delete.rawValue,
                        baseRev: 0,
                        payloadData: nil,
                        createdAt: Date(),
                        sequence: seq
                    )
                    context.insert(entry)
                    seq += 1
                }
            } else if (!isSeen && !isTombstoned) || hadPending {
                guard let record = decodeInkRecord(row) else { continue }
                let payload = InkOutboxUpsertPayload(
                    locator: record.locator,
                    color: record.color,
                    opacity: record.opacity,
                    width: record.width,
                    strokes: record.strokes,
                    layout: record.layout,
                    fileSha256: record.fileSha256,
                    clientData: record.clientData,
                    clientCreatedAt: record.clientCreatedAt
                )
                let entry = InkSyncOutboxEntry(
                    opId: UUID(),
                    annotationId: row.annotationId,
                    bookId: isSeen ? row.bookId : nil,
                    bookFingerprintKey: row.bookFingerprintKey,
                    fileSha256: row.fileSha256,
                    action: InkOutboxAction.upsert.rawValue,
                    baseRev: 0,
                    payloadData: try encoder.encode(payload),
                    createdAt: Date(),
                    sequence: seq
                )
                context.insert(entry)
                seq += 1
            }
        }

        try rebasePositionStatesForEpochChange(in: context)
        try applyPulledPositions(batch.positions, snapshot: true, in: context)
        try rebaseAnnotationStatesForEpochChange(seen: Set(batch.annotations.map(\.id)).union(batch.unparsedAnnotationIds), in: context)
        let annotationsChanged = try applyPulledAnnotations(batch.annotations, snapshot: true, in: context)

        let state = try fetchOrCreateSyncState(in: context)
        state.syncCursor = batch.cursor
        state.syncEpoch = batch.epoch
        state.tenantId = batch.tenantId
        state.headRev = batch.headRev

        try context.save()
        postAnnotationsDidChange()
        if annotationsChanged { postPulledAnnotationChanges() }
    }

    func applyTenantChangedSnapshotResync(_ batch: InkPullChangeBatch) async throws {
        try applyTenantReconciliation(batch, rebuildOutboxForEpochChange: false)
    }

    func applyTenantAndEpochChangedSnapshotResync(_ batch: InkPullChangeBatch) async throws {
        try applyTenantReconciliation(batch, rebuildOutboxForEpochChange: true)
    }

    // MARK: - Private Reconciliation Helpers

    private func applyTenantReconciliation(
        _ batch: InkPullChangeBatch,
        rebuildOutboxForEpochChange: Bool
    ) throws {
        let context = ModelContext(modelContainer)

        let liveNewBooks = batch.books.filter { !$0.purged }
        let seenBookIds = Set(liveNewBooks.map(\.bookId))
        let seenBookShas = Set(liveNewBooks.compactMap(\.fileSha256).filter { !$0.isEmpty })
        let seenBookFingerprints = Set(liveNewBooks.compactMap(\.fingerprintKey).filter { !$0.isEmpty })

        // Identify evicted old-tenant synced books absent from the new tenant's snapshot.
        let existingSyncedBooks = try context.fetch(FetchDescriptor<ShpindexSyncedBook>())
        var evictedBookIds = Set<String>()
        var evictedShas = Set<String>()
        var evictedFingerprints = Set<String>()

        for oldBook in existingSyncedBooks {
            if !seenBookIds.contains(oldBook.bookId) {
                evictedBookIds.insert(oldBook.bookId)
                if let sha = oldBook.fileSha256, !sha.isEmpty, !seenBookShas.contains(sha) {
                    evictedShas.insert(sha)
                }
                if let fp = oldBook.fingerprintKey, !fp.isEmpty, !seenBookFingerprints.contains(fp) {
                    evictedFingerprints.insert(fp)
                }
                context.delete(oldBook)
            }
        }
        upsertSyncedBooks(batch.books, in: context, forceRev: rebuildOutboxForEpochChange)

        let seenInkIds = Set(batch.inkUpserts.map(\.id))
        let tombstonedInkIds = Set(batch.annotationTombstones.map(\.id))

        // Snapshot existing outbox ops before modifying/discarding them.
        let oldOutbox = try context.fetch(FetchDescriptor<InkSyncOutboxEntry>())
        let pendingByAnnotation = Dictionary(grouping: oldOutbox, by: \.annotationId)

        let targetsEvictedBook: (InkAnnotation) -> Bool = { row in
            evictedBookIds.contains(row.bookId) ||
            (row.fileSha256.map { evictedShas.contains($0) } ?? false) ||
            (!row.bookFingerprintKey.isEmpty && evictedFingerprints.contains(row.bookFingerprintKey))
        }

        // Apply live ink upserts from the new tenant's snapshot while preserving
        // pending local values/deletions for retained seen annotations (finding #4).
        // One fetch per batch, not per row (task 0142).
        let inkLookup = try InkPullLookup(inkIds: batch.inkUpserts.map(\.id), in: context)
        for ink in batch.inkUpserts {
            if pendingByAnnotation[ink.id] != nil {
                if let existing = inkLookup.inkRow(ink.id) {
                    let sameBookAsSnapshot =
                        existing.bookId == ink.bookId ||
                        (existing.fileSha256 != nil && !existing.fileSha256!.isEmpty && existing.fileSha256 == ink.fileSha256) ||
                        !targetsEvictedBook(existing)
                    if sameBookAsSnapshot {
                        recordServerBaseline(
                            for: existing,
                            from: ink,
                            forceBaselineRev: true,
                            rebaseRev: rebuildOutboxForEpochChange,
                            tenantId: batch.tenantId,
                            lookup: inkLookup,
                            in: context
                        )
                        continue
                    }
                }
            }
            try upsertServerInkAnnotation(ink, in: context, forceOverwrite: true, tenantId: batch.tenantId, lookup: inkLookup)
        }
        let tombstoneInk = try inkRows(ids: batch.annotationTombstones.map(\.id), in: context)
        for tombstone in batch.annotationTombstones {
            for row in tombstoneInk[tombstone.id] ?? [] { context.delete(row) }
        }

        // Evict old-tenant synced ink rows and any ink row targeting an evicted old-tenant book.
        let allInk = try context.fetch(FetchDescriptor<InkAnnotation>())
        var evictedAnnotationIds = tombstonedInkIds
        for row in allInk {
            let isUnseenSyncedRow = row.hasSyncedProvenance && !seenInkIds.contains(row.annotationId)

            if targetsEvictedBook(row) || isUnseenSyncedRow {
                evictedAnnotationIds.insert(row.annotationId)
                context.delete(row)
            }
        }

        // Outbox handling:
        if rebuildOutboxForEpochChange {
            // §9 tenant_and_epoch_changed: discard entire old outbox, then rebuild
            // with fresh op_ids and base_rev = 0 ONLY for retained non-evicted state.
            for entry in oldOutbox {
                context.delete(entry)
            }
            let encoder = JSONEncoder()
            var seq: Int64 = 1
            let survivingInk = try context.fetch(FetchDescriptor<InkAnnotation>())
            for row in survivingInk where !evictedAnnotationIds.contains(row.annotationId) {
                let isSeen = seenInkIds.contains(row.annotationId)
                let hadPending = pendingByAnnotation[row.annotationId] != nil
                let isNeverSynced = !row.hasSyncedProvenance
                if !row.tombstoned && (isNeverSynced || (isSeen && hadPending)) {
                    guard let record = decodeInkRecord(row) else { continue }
                    let payload = InkOutboxUpsertPayload(
                        locator: record.locator,
                        color: record.color,
                        opacity: record.opacity,
                        width: record.width,
                        strokes: record.strokes,
                        layout: record.layout,
                        fileSha256: record.fileSha256,
                        clientData: record.clientData,
                        clientCreatedAt: record.clientCreatedAt
                    )
                    let entry = InkSyncOutboxEntry(
                        opId: UUID(),
                        annotationId: row.annotationId,
                        bookId: seenBookIds.contains(row.bookId) ? row.bookId : nil,
                        bookFingerprintKey: row.bookFingerprintKey,
                        fileSha256: row.fileSha256,
                        action: InkOutboxAction.upsert.rawValue,
                        baseRev: 0,
                        payloadData: try encoder.encode(payload),
                        createdAt: Date(),
                        sequence: seq
                    )
                    context.insert(entry)
                    seq += 1
                } else if row.tombstoned && isSeen && hadPending {
                    let entry = InkSyncOutboxEntry(
                        opId: UUID(),
                        annotationId: row.annotationId,
                        bookId: seenBookIds.contains(row.bookId) ? row.bookId : nil,
                        bookFingerprintKey: row.bookFingerprintKey,
                        fileSha256: row.fileSha256,
                        action: InkOutboxAction.delete.rawValue,
                        baseRev: 0,
                        payloadData: nil,
                        createdAt: Date(),
                        sequence: seq
                    )
                    context.insert(entry)
                    seq += 1
                }
            }
        } else {
            // §9 tenant_changed: remove pending outbox ops targeting evicted books or evicted annotations;
            // keep never-synced local-only ops untouched.
            for entry in oldOutbox {
                let targetsEvictedBook =
                    (entry.bookId.map { evictedBookIds.contains($0) } ?? false) ||
                    (entry.fileSha256.map { evictedShas.contains($0) } ?? false) ||
                    (!entry.bookFingerprintKey.isEmpty && evictedFingerprints.contains(entry.bookFingerprintKey))
                if targetsEvictedBook || evictedAnnotationIds.contains(entry.annotationId) {
                    context.delete(entry)
                }
            }
        }

        try evictPositionStates(bookIds: evictedBookIds, in: context)
        if rebuildOutboxForEpochChange { try rebasePositionStatesForEpochChange(in: context) }
        try applyPulledPositions(batch.positions, snapshot: true, in: context)
        let seenAnnotations = Set(batch.annotations.map(\.id)).union(batch.unparsedAnnotationIds)
        let evictedLocalAnnotations = try evictAnnotationStates(bookIds: evictedBookIds, seen: seenAnnotations, in: context)
        if rebuildOutboxForEpochChange {
            try rebaseAnnotationStatesForEpochChange(seen: seenAnnotations, in: context)
        }
        let annotationsChanged = try applyPulledAnnotations(batch.annotations, snapshot: true, in: context)

        let state = try fetchOrCreateSyncState(in: context)
        state.syncCursor = batch.cursor
        state.syncEpoch = batch.epoch
        state.tenantId = batch.tenantId
        state.headRev = batch.headRev

        try context.save()
        postAnnotationsDidChange()
        if annotationsChanged || evictedLocalAnnotations { postPulledAnnotationChanges() }
    }

    private func upsertTeammateInkRow(
        _ record: TeammateInkAnnotationRecord,
        lookup: InkPullLookup,
        in context: ModelContext
    ) throws {
        let strokesData = try InkPayloadValidator.validateStrokes(record.strokes)
        let encoder = JSONEncoder()
        let locatorData = try encoder.encode(record.locator)
        let layoutData = try encoder.encode(record.layout)

        let key = TeammateInkAnnotation.makeCompositeKey(
            userId: record.userId,
            annotationId: record.annotationId
        )
        let resolvedFP = resolveFingerprintKey(
            in: context,
            existingKey: record.bookFingerprintKey ?? "",
            bookId: record.bookId,
            fileSha256: record.fileSha256,
            lookup: lookup
        )

        if let existing = lookup.teammateRow(key) {
            existing.bookId = record.bookId
            existing.bookFingerprintKey = resolvedFP.isEmpty ? existing.bookFingerprintKey : resolvedFP
            existing.fileSha256 = record.fileSha256 ?? existing.fileSha256
            existing.locatorData = locatorData
            existing.color = record.color
            existing.opacity = record.opacity
            existing.width = record.width
            existing.strokesData = strokesData
            existing.layoutData = layoutData
            existing.rev = record.rev
            existing.clientCreatedAt = record.clientCreatedAt ?? existing.clientCreatedAt
            existing.createdAt = record.createdAt ?? existing.createdAt
            existing.updatedAt = record.updatedAt ?? existing.updatedAt
        } else {
            let model = TeammateInkAnnotation(
                userId: record.userId,
                annotationId: record.annotationId,
                bookId: record.bookId,
                bookFingerprintKey: resolvedFP.isEmpty ? nil : resolvedFP,
                fileSha256: record.fileSha256,
                locatorData: locatorData,
                color: record.color,
                opacity: record.opacity,
                width: record.width,
                strokesData: strokesData,
                layoutData: layoutData,
                rev: record.rev,
                clientCreatedAt: record.clientCreatedAt,
                createdAt: record.createdAt,
                updatedAt: record.updatedAt
            )
            context.insert(model)
            lookup.didInsert(model)
        }
    }
}
