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
        upsertSyncedBooks(batch.books, in: context)

        let pendingOutbox = try context.fetch(FetchDescriptor<InkSyncOutboxEntry>())
        let pendingAnnotationIds = Set(pendingOutbox.map(\.annotationId))

        for ink in batch.inkUpserts {
            if pendingAnnotationIds.contains(ink.id) {
                let targetId = ink.id
                let pred = #Predicate<InkAnnotation> { $0.annotationId == targetId }
                if let existing = try context.fetch(FetchDescriptor<InkAnnotation>(predicate: pred)).first,
                   existing.rev >= ink.rev {
                    continue
                }
            }
            try upsertServerInkAnnotation(ink, in: context, forceOverwrite: false)
        }

        for tombstone in batch.annotationTombstones {
            let targetId = tombstone.id
            let pred = #Predicate<InkAnnotation> { $0.annotationId == targetId }
            if let existing = try context.fetch(FetchDescriptor<InkAnnotation>(predicate: pred)).first {
                if existing.rev <= tombstone.rev {
                    existing.deleted = true
                    existing.rev = tombstone.rev
                    existing.strokesData = Data()
                    existing.updatedAt = Date()
                }
            }
        }

        let state = fetchOrCreateSyncState(in: context)
        state.syncCursor = batch.cursor
        state.syncEpoch = batch.epoch
        state.tenantId = batch.tenantId
        state.headRev = max(state.headRev, batch.headRev)

        try context.save()
        postAnnotationsDidChange()
    }

    func applyIncrementalTeamPull(_ batch: TeamInkChangeBatch) async throws {
        let context = ModelContext(modelContainer)

        for event in batch.events {
            switch event {
            case .upsert(let record):
                try upsertTeammateInkRow(record, in: context)
            case .deleteAnnotation(let userId, let annotationId):
                let key = TeammateInkAnnotation.makeCompositeKey(userId: userId, annotationId: annotationId)
                let pred = #Predicate<TeammateInkAnnotation> { $0.compositeKey == key }
                for row in try context.fetch(FetchDescriptor<TeammateInkAnnotation>(predicate: pred)) {
                    context.delete(row)
                }
            case .evictMember(let userId):
                let pred = #Predicate<TeammateInkAnnotation> { $0.userId == userId }
                for row in try context.fetch(FetchDescriptor<TeammateInkAnnotation>(predicate: pred)) {
                    context.delete(row)
                }
            }
        }

        let state = fetchOrCreateSyncState(in: context)
        state.teamCursor = batch.cursor
        state.teamHeadRev = max(state.teamHeadRev, batch.headRev)

        try context.save()
        postAnnotationsDidChange()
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
        for record in records {
            try upsertTeammateInkRow(record, in: context)
        }
        let state = fetchOrCreateSyncState(in: context)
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

        for ink in batch.inkUpserts {
            if pendingIds.contains(ink.id) {
                continue
            }
            try upsertServerInkAnnotation(ink, in: context, forceOverwrite: true)
        }

        let allLocal = try context.fetch(FetchDescriptor<InkAnnotation>())
        for row in allLocal {
            // Delete synced local rows (rev > 0) unseen in snapshot with no pending outbox ops.
            if row.rev > 0 && !seenIds.contains(row.annotationId) && !pendingIds.contains(row.annotationId) {
                context.delete(row)
            }
        }

        let state = fetchOrCreateSyncState(in: context)
        state.syncCursor = batch.cursor
        state.syncEpoch = batch.epoch
        state.tenantId = batch.tenantId
        state.headRev = batch.headRev

        try context.save()
        postAnnotationsDidChange()
    }

    func applyEpochChangedSnapshotResync(_ batch: InkPullChangeBatch) async throws {
        let context = ModelContext(modelContainer)
        upsertSyncedBooks(batch.books, in: context)

        let oldOutbox = try context.fetch(FetchDescriptor<InkSyncOutboxEntry>())
        let pendingByAnnotation = Dictionary(grouping: oldOutbox, by: \.annotationId)
        for entry in oldOutbox {
            context.delete(entry)
        }

        let seenIds = Set(batch.inkUpserts.map(\.id))
        let tombstonedIds = Set(batch.annotationTombstones.map(\.id))

        for ink in batch.inkUpserts {
            if pendingByAnnotation[ink.id] == nil {
                try upsertServerInkAnnotation(ink, in: context, forceOverwrite: true)
            }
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

            if row.deleted {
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

        let state = fetchOrCreateSyncState(in: context)
        state.syncCursor = batch.cursor
        state.syncEpoch = batch.epoch
        state.tenantId = batch.tenantId
        state.headRev = batch.headRev

        try context.save()
        postAnnotationsDidChange()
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
        upsertSyncedBooks(batch.books, in: context)

        let seenInkIds = Set(batch.inkUpserts.map(\.id))
        let tombstonedInkIds = Set(batch.annotationTombstones.map(\.id))

        // Snapshot existing outbox ops before modifying/discarding them.
        let oldOutbox = try context.fetch(FetchDescriptor<InkSyncOutboxEntry>())
        let pendingByAnnotation = Dictionary(grouping: oldOutbox, by: \.annotationId)

        // Apply returned tombstones & live ink upserts from the new tenant's snapshot.
        for ink in batch.inkUpserts {
            try upsertServerInkAnnotation(ink, in: context, forceOverwrite: true)
        }
        for tombstone in batch.annotationTombstones {
            let targetId = tombstone.id
            let pred = #Predicate<InkAnnotation> { $0.annotationId == targetId }
            for row in try context.fetch(FetchDescriptor<InkAnnotation>(predicate: pred)) {
                context.delete(row)
            }
        }

        // Evict old-tenant synced ink rows and any ink row targeting an evicted old-tenant book.
        let allInk = try context.fetch(FetchDescriptor<InkAnnotation>())
        var evictedAnnotationIds = tombstonedInkIds
        for row in allInk {
            let targetsEvictedBook =
                evictedBookIds.contains(row.bookId) ||
                (row.fileSha256.map { evictedShas.contains($0) } ?? false) ||
                (!row.bookFingerprintKey.isEmpty && evictedFingerprints.contains(row.bookFingerprintKey))
            let isUnseenSyncedRow = row.rev > 0 && !seenInkIds.contains(row.annotationId)

            if targetsEvictedBook || isUnseenSyncedRow {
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
                if !row.deleted && (row.rev == 0 || (isSeen && hadPending)) {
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
                } else if row.deleted && isSeen && hadPending {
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

        let state = fetchOrCreateSyncState(in: context)
        state.syncCursor = batch.cursor
        state.syncEpoch = batch.epoch
        state.tenantId = batch.tenantId
        state.headRev = batch.headRev

        try context.save()
        postAnnotationsDidChange()
    }

    private func upsertTeammateInkRow(
        _ record: TeammateInkAnnotationRecord,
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
        let pred = #Predicate<TeammateInkAnnotation> { $0.compositeKey == key }
        var descriptor = FetchDescriptor<TeammateInkAnnotation>(predicate: pred)
        descriptor.fetchLimit = 1

        let resolvedFP = resolveFingerprintKey(
            in: context,
            existingKey: record.bookFingerprintKey ?? "",
            bookId: record.bookId,
            fileSha256: record.fileSha256
        )

        if let existing = try context.fetch(descriptor).first {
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
        }
    }
}
