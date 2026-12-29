// Purpose: Actor-isolated SwiftData CRUD and push/pull state mutations for
// translucent highlighter ink annotations (task 0023 §4, sync-protocol.md §5–§8).
// Full snapshot reconciliations live in `PersistenceActor+InkReconcile.swift`.
//
// @coordinates-with: InkAnnotation.swift, InkRecords.swift,
//   PersistenceActor+InkReconcile.swift, ShpindexInkSyncClient.swift

import Foundation
import SwiftData
import OSLog
import os

extension PersistenceActor: InkPersisting {

    private static let inkLogger = TailLogger(subsystem: "com.elialbert.shpindle", category: "InkPersistence")

    // MARK: - Caller Ink CRUD

    func fetchLiveInkAnnotations(
        bookFingerprintKey: String,
        bookId: String? = nil,
        fileSha256: String? = nil
    ) async throws -> [InkAnnotationRecord] {
        let context = ModelContext(modelContainer)
        let descriptor = FetchDescriptor<InkAnnotation>(
            sortBy: [SortDescriptor(\.createdAt, order: .forward)]
        )
        let rows = try context.fetch(descriptor)
        return rows.compactMap { row in
            guard !row.tombstoned else { return nil }
            let matchesBook =
                row.bookFingerprintKey == bookFingerprintKey ||
                (bookId != nil && !bookId!.isEmpty && row.bookId == bookId) ||
                (fileSha256 != nil && !fileSha256!.isEmpty && row.fileSha256 == fileSha256)
            guard matchesBook else { return nil }
            return decodeInkRecord(row)
        }
    }

    func fetchAllInkAnnotations(includeDeleted: Bool = false) async throws -> [InkAnnotationRecord] {
        let context = ModelContext(modelContainer)
        let descriptor = FetchDescriptor<InkAnnotation>(
            sortBy: [SortDescriptor(\.createdAt, order: .forward)]
        )
        let rows = try context.fetch(descriptor)
        return rows.compactMap { row in
            if !includeDeleted && row.tombstoned { return nil }
            return decodeInkRecord(row)
        }
    }

    func fetchInkAnnotation(id: UUID) async throws -> InkAnnotationRecord? {
        let context = ModelContext(modelContainer)
        let predicate = #Predicate<InkAnnotation> { $0.annotationId == id }
        var descriptor = FetchDescriptor<InkAnnotation>(predicate: predicate)
        descriptor.fetchLimit = 1
        guard let row = try context.fetch(descriptor).first else { return nil }
        return decodeInkRecord(row)
    }

    func saveLocalInkUpsert(_ record: InkAnnotationRecord) async throws -> InkOutboxOpRecord {
        let strokesData = try InkPayloadValidator.validateStrokes(record.strokes)
        try InkPayloadValidator.validateParameters(
            color: record.color,
            opacity: record.opacity,
            width: record.width
        )
        let encoder = JSONEncoder()
        let locatorData = try encoder.encode(record.locator)
        let layoutData = try encoder.encode(record.layout)

        let context = ModelContext(modelContainer)
        let targetId = record.id
        let predicate = #Predicate<InkAnnotation> { $0.annotationId == targetId }
        var descriptor = FetchDescriptor<InkAnnotation>(predicate: predicate)
        descriptor.fetchLimit = 1

        let existing = try context.fetch(descriptor).first
        // Undo can replay a drawing captured before an account reset. In an
        // owned partition, only persisted rows supply server revision metadata.
        let state = existing == nil ? try fetchSyncState(in: context) : nil
        let isNewToAccount = state.map { $0.stateKey != InkSyncState.defaultKey } ?? false
        let baseRev = existing?.rev ?? (isNewToAccount ? 0 : record.rev)
        let resolvedServerBookId = resolveServerBookId(
            in: context,
            candidateBookId: existing?.bookId ?? record.bookId,
            fingerprintKey: record.bookFingerprintKey,
            fileSha256: record.fileSha256
        )

        if let existing {
            existing.bookId = resolvedServerBookId ?? record.bookId
            existing.bookFingerprintKey = record.bookFingerprintKey
            existing.fileSha256 = record.fileSha256 ?? existing.fileSha256
            existing.locatorData = locatorData
            existing.color = record.color
            existing.opacity = record.opacity
            existing.width = record.width
            existing.strokesData = strokesData
            existing.layoutData = layoutData
            existing.clientData = record.clientData
            existing.tombstoned = false
            existing.updatedAt = record.updatedAt
        } else {
            let model = InkAnnotation(
                annotationId: record.id,
                bookId: resolvedServerBookId ?? (isNewToAccount ? record.bookFingerprintKey : record.bookId),
                bookFingerprintKey: record.bookFingerprintKey,
                fileSha256: record.fileSha256,
                locatorData: locatorData,
                color: record.color,
                opacity: record.opacity,
                width: record.width,
                strokesData: strokesData,
                layoutData: layoutData,
                clientData: record.clientData,
                rev: baseRev,
                serverBaselineRev: isNewToAccount ? 0 : record.serverBaselineRev,
                serverBaselineDeleted: !isNewToAccount && record.serverBaselineDeleted,
                hasSynced: !isNewToAccount && record.hasSynced,
                syncedTenantId: isNewToAccount ? nil : record.syncedTenantId,
                tombstoned: false,
                clientCreatedAt: record.clientCreatedAt,
                createdAt: record.createdAt,
                updatedAt: record.updatedAt
            )
            context.insert(model)
        }

        let payload = InkOutboxUpsertPayload(
            locator: record.locator,
            color: record.color,
            opacity: record.opacity,
            width: record.width,
            strokes: record.strokes,
            layout: record.layout,
            fileSha256: record.fileSha256,
            clientData: record.clientData,
            clientCreatedAt: existing?.clientCreatedAt ?? record.clientCreatedAt
        )
        let payloadData = try encoder.encode(payload)
        let seq = nextOutboxSequence(in: context)
        let opEntry = InkSyncOutboxEntry(
            opId: UUID(),
            annotationId: record.id,
            bookId: resolvedServerBookId,
            bookFingerprintKey: record.bookFingerprintKey,
            fileSha256: record.fileSha256,
            action: InkOutboxAction.upsert.rawValue,
            baseRev: baseRev,
            payloadData: payloadData,
            createdAt: Date(),
            sequence: seq
        )
        context.insert(opEntry)
        try context.save()
        postAnnotationsDidChange()
        return decodeOutboxRecord(opEntry)
    }

    func saveLocalInkDelete(
        annotationId: UUID,
        bookFingerprintKey: String,
        bookId: String?,
        fileSha256: String?
    ) async throws -> InkOutboxOpRecord? {
        let context = ModelContext(modelContainer)
        let predicate = #Predicate<InkAnnotation> { $0.annotationId == annotationId }
        var descriptor = FetchDescriptor<InkAnnotation>(predicate: predicate)
        descriptor.fetchLimit = 1
        guard let existing = try context.fetch(descriptor).first else {
            return nil
        }
        let baseRev = existing.rev
        let resolvedServerBookId = resolveServerBookId(
            in: context,
            candidateBookId: bookId ?? existing.bookId,
            fingerprintKey: existing.bookFingerprintKey,
            fileSha256: fileSha256 ?? existing.fileSha256
        )
        existing.tombstoned = true
        existing.updatedAt = Date()

        let seq = nextOutboxSequence(in: context)
        let opEntry = InkSyncOutboxEntry(
            opId: UUID(),
            annotationId: annotationId,
            bookId: resolvedServerBookId,
            bookFingerprintKey: bookFingerprintKey.isEmpty ? existing.bookFingerprintKey : bookFingerprintKey,
            fileSha256: fileSha256 ?? existing.fileSha256,
            action: InkOutboxAction.delete.rawValue,
            baseRev: baseRev,
            payloadData: nil,
            createdAt: Date(),
            sequence: seq
        )
        context.insert(opEntry)
        try context.save()
        postAnnotationsDidChange()
        return decodeOutboxRecord(opEntry)
    }

    // MARK: - Teammate Ink Cache

    func fetchTeammateInkAnnotations(
        bookFingerprintKey: String? = nil,
        bookId: String? = nil,
        fileSha256: String? = nil
    ) async throws -> [TeammateInkAnnotationRecord] {
        let context = ModelContext(modelContainer)
        let descriptor = FetchDescriptor<TeammateInkAnnotation>(
            sortBy: [SortDescriptor(\.rev, order: .forward)]
        )
        let rows = try context.fetch(descriptor)
        return rows.compactMap { row in
            let matchesBook =
                (bookFingerprintKey != nil && row.bookFingerprintKey == bookFingerprintKey) ||
                (bookId != nil && !bookId!.isEmpty && row.bookId == bookId) ||
                (fileSha256 != nil && !fileSha256!.isEmpty && row.fileSha256 == fileSha256)
            guard matchesBook else { return nil }
            return decodeTeammateInkRecord(row)
        }
    }

    func fetchAllTeammateInkAnnotations() async throws -> [TeammateInkAnnotationRecord] {
        let context = ModelContext(modelContainer)
        let descriptor = FetchDescriptor<TeammateInkAnnotation>(
            sortBy: [SortDescriptor(\.rev, order: .forward)]
        )
        return try context.fetch(descriptor).compactMap { decodeTeammateInkRecord($0) }
    }

    // MARK: - Outbox, Sync State & Synced Books

    /// There is one active ink partition. The row key encodes its owner; the
    /// legacy "default" key has unknown ownership. The outbox shares this owner.
    func prepareInkSyncAccount(_ accountKey: String, reset: Bool) throws -> Bool {
        let context = ModelContext(modelContainer)
        let ownerKey = "account:\(accountKey)"
        let state = try fetchSyncState(in: context)
        if state?.stateKey == ownerKey { return true }

        let books = try context.fetch(FetchDescriptor<ShpindexSyncedBook>())
        let teammates = try context.fetch(FetchDescriptor<TeammateInkAnnotation>())
        let drawings = try context.fetch(FetchDescriptor<InkAnnotation>())
        let hasPreviousSync = state.map { row in
            row.stateKey != InkSyncState.defaultKey || row.syncCursor != nil ||
                row.teamCursor != nil || row.syncEpoch != nil || row.tenantId != nil ||
                row.headRev != 0 || row.teamHeadRev != 0
        } ?? false
        if !reset && (hasPreviousSync || !books.isEmpty ||
                      !teammates.isEmpty || drawings.contains(where: \.hasSyncedProvenance)) {
            return false
        }

        if reset {
            for op in try context.fetch(FetchDescriptor<InkSyncOutboxEntry>()) { context.delete(op) }
            for book in books { context.delete(book) }
            for teammate in teammates { context.delete(teammate) }
            try deleteAllPositionStates(in: context)
            // Task 0095: the new account backfills this device's annotations again.
            try deleteAllAnnotationSyncState(in: context)
            let encoder = JSONEncoder()
            var sequence: Int64 = 0
            let booksByID = Dictionary(uniqueKeysWithValues: books.map { ($0.bookId, $0) })
            for row in drawings {
                if row.hasSyncedProvenance {
                    context.delete(row)
                    continue
                }
                if let book = booksByID[row.bookId] {
                    if row.bookFingerprintKey.isEmpty { row.bookFingerprintKey = book.fingerprintKey ?? "" }
                    row.fileSha256 = row.fileSha256 ?? book.fileSha256
                }
                row.bookId = row.bookFingerprintKey
                guard !row.tombstoned, let record = decodeInkRecord(row) else { continue }
                sequence += 1
                let payload = InkOutboxUpsertPayload(
                    locator: record.locator, color: record.color, opacity: record.opacity,
                    width: record.width, strokes: record.strokes, layout: record.layout,
                    fileSha256: record.fileSha256, clientData: record.clientData,
                    clientCreatedAt: record.clientCreatedAt
                )
                context.insert(InkSyncOutboxEntry(
                    opId: UUID(), annotationId: row.annotationId, bookId: nil,
                    bookFingerprintKey: row.bookFingerprintKey, fileSha256: row.fileSha256,
                    action: InkOutboxAction.upsert.rawValue, baseRev: 0,
                    payloadData: try encoder.encode(payload), createdAt: Date(), sequence: sequence
                ))
            }
        }

        let ownedState = state ?? InkSyncState()
        if state == nil { context.insert(ownedState) }
        ownedState.stateKey = ownerKey
        ownedState.syncCursor = nil
        ownedState.teamCursor = nil
        ownedState.syncEpoch = nil
        ownedState.tenantId = nil
        ownedState.headRev = 0
        ownedState.teamHeadRev = 0
        try context.save()
        if reset { postAnnotationsDidChange() }
        return true
    }

    func fetchPendingInkOutboxOps() async throws -> [InkOutboxOpRecord] {
        let context = ModelContext(modelContainer)
        let descriptor = FetchDescriptor<InkSyncOutboxEntry>(
            sortBy: [SortDescriptor(\.sequence, order: .forward)]
        )
        return try context.fetch(descriptor).map { decodeOutboxRecord($0) }
    }

    func fetchInkSyncState() async throws -> InkSyncCursorState {
        let context = ModelContext(modelContainer)
        let state = try fetchOrCreateSyncState(in: context)
        return InkSyncCursorState(
            syncCursor: state.syncCursor,
            syncEpoch: state.syncEpoch,
            tenantId: state.tenantId,
            teamCursor: state.teamCursor,
            headRev: state.headRev,
            teamHeadRev: state.teamHeadRev,
            ownerKey: state.stateKey
        )
    }

    func fetchSyncedBooks() async throws -> [ShpindexBookRecord] {
        let context = ModelContext(modelContainer)
        return try context.fetch(FetchDescriptor<ShpindexSyncedBook>()).map {
            ShpindexBookRecord(
                bookId: $0.bookId,
                fingerprintKey: $0.fingerprintKey,
                fileSha256: $0.fileSha256,
                rev: $0.rev,
                removed: $0.removed,
                purged: $0.purged
            )
        }
    }

    func upsertSyncedBooks(_ books: [ShpindexBookRecord]) async throws {
        let context = ModelContext(modelContainer)
        upsertSyncedBooks(books, in: context)
        try context.save()
    }

    // MARK: - Push Result Application

    func applyPushApplied(
        opId: UUID,
        annotationId: UUID,
        newRev: Int64,
        resolvedBookId: String?
    ) async throws {
        let context = ModelContext(modelContainer)
        deleteOutboxEntry(opId: opId, in: context)
        let predicate = #Predicate<InkAnnotation> { $0.annotationId == annotationId }
        var descriptor = FetchDescriptor<InkAnnotation>(predicate: predicate)
        descriptor.fetchLimit = 1
        if let row = try context.fetch(descriptor).first {
            row.rev = max(row.rev, newRev)
            row.serverBaselineRev = max(row.serverBaselineRev, newRev)
            row.hasSynced = true
            if let tenantId = try currentTenantId(in: context) {
                row.syncedTenantId = tenantId
            }
            if let resolvedBookId, !resolvedBookId.isEmpty {
                row.bookId = resolvedBookId
            }
            let remainingPred = #Predicate<InkSyncOutboxEntry> { $0.annotationId == annotationId }
            let remainingOps = (try? context.fetch(FetchDescriptor<InkSyncOutboxEntry>(predicate: remainingPred))) ?? []
            if remainingOps.isEmpty {
                row.serverBaselineDeleted = row.tombstoned
            }
        }
        try context.save()
    }

    func applyPushAdoptEntity(opId: UUID, entity: InkAnnotationRecord) async throws {
        let context = ModelContext(modelContainer)
        deleteOutboxEntry(opId: opId, in: context)
        try upsertServerInkAnnotation(
            entity,
            in: context,
            forceOverwrite: true,
            tenantId: try currentTenantId(in: context)
        )
        try context.save()
        postAnnotationsDidChange()
    }

    func applyPushGone(opId: UUID, annotationId: UUID) async throws {
        let context = ModelContext(modelContainer)
        deleteOutboxEntry(opId: opId, in: context)
        // Drop any other pending outbox ops for the tombstoned annotation.
        let outboxPredicate = #Predicate<InkSyncOutboxEntry> { $0.annotationId == annotationId }
        for entry in try context.fetch(FetchDescriptor<InkSyncOutboxEntry>(predicate: outboxPredicate)) {
            context.delete(entry)
        }
        let predicate = #Predicate<InkAnnotation> { $0.annotationId == annotationId }
        for row in try context.fetch(FetchDescriptor<InkAnnotation>(predicate: predicate)) {
            context.delete(row)
        }
        try context.save()
        postAnnotationsDidChange()
    }

    func clearRejectedOutboxOp(opId: UUID) async throws {
        let context = ModelContext(modelContainer)
        deleteOutboxEntry(opId: opId, in: context)
        try context.save()
    }

    // MARK: - Internal Helpers (shared with +InkReconcile)

    private func fetchSyncState(in context: ModelContext) throws -> InkSyncState? {
        var descriptor = FetchDescriptor<InkSyncState>()
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    func fetchOrCreateSyncState(in context: ModelContext) throws -> InkSyncState {
        if let existing = try fetchSyncState(in: context) { return existing }
        let fresh = InkSyncState()
        context.insert(fresh)
        return fresh
    }

    func currentTenantId(in context: ModelContext) throws -> String? {
        guard let tenantId = try fetchSyncState(in: context)?.tenantId, !tenantId.isEmpty else {
            return nil
        }
        return tenantId
    }

    func deleteOutboxEntry(opId: UUID, in context: ModelContext) {
        let predicate = #Predicate<InkSyncOutboxEntry> { $0.opId == opId }
        if let matches = try? context.fetch(FetchDescriptor<InkSyncOutboxEntry>(predicate: predicate)) {
            for entry in matches { context.delete(entry) }
        }
    }

    func nextOutboxSequence(in context: ModelContext) -> Int64 {
        var descriptor = FetchDescriptor<InkSyncOutboxEntry>(
            sortBy: [SortDescriptor(\.sequence, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        let maxSeq = (try? context.fetch(descriptor).first?.sequence) ?? 0
        return maxSeq + 1
    }

    func resolveServerBookId(
        in context: ModelContext,
        candidateBookId: String?,
        fingerprintKey: String,
        fileSha256: String?
    ) -> String? {
        guard let books = try? context.fetch(FetchDescriptor<ShpindexSyncedBook>()) else {
            return nil
        }
        if let candidate = candidateBookId, !candidate.isEmpty,
           books.contains(where: { $0.bookId == candidate && !$0.purged }) {
            return candidate
        }
        if let sha = fileSha256, !sha.isEmpty,
           let matched = books.first(where: { $0.fileSha256 == sha && !$0.purged }) {
            return matched.bookId
        }
        if let matched = books.first(where: { $0.fingerprintKey == fingerprintKey && !$0.purged }) {
            return matched.bookId
        }
        return nil
    }

    func upsertSyncedBooks(
        _ books: [ShpindexBookRecord],
        in context: ModelContext,
        forceRev: Bool = false
    ) {
        guard !books.isEmpty else { return }
        let existingAll = (try? context.fetch(FetchDescriptor<ShpindexSyncedBook>())) ?? []
        var byId: [String: ShpindexSyncedBook] = [:]
        for item in existingAll { byId[item.bookId] = item }

        for book in books {
            if let existing = byId[book.bookId] {
                existing.fingerprintKey = book.fingerprintKey ?? existing.fingerprintKey
                existing.fileSha256 = book.fileSha256 ?? existing.fileSha256
                existing.rev = forceRev ? book.rev : max(existing.rev, book.rev)
                existing.removed = book.removed
                existing.purged = book.purged
                // Task 0105: a purged book's open position offer can never be answered.
                if book.purged { try? closePositionOffer(bookId: book.bookId, in: context) }
            } else {
                let model = ShpindexSyncedBook(
                    bookId: book.bookId,
                    fingerprintKey: book.fingerprintKey,
                    fileSha256: book.fileSha256,
                    rev: book.rev,
                    removed: book.removed,
                    purged: book.purged
                )
                context.insert(model)
                byId[book.bookId] = model
            }
        }
    }

    func upsertServerInkAnnotation(
        _ record: InkAnnotationRecord,
        in context: ModelContext,
        forceOverwrite: Bool,
        tenantId: String? = nil,
        lookup: InkPullLookup? = nil
    ) throws {
        let strokesData = try InkPayloadValidator.validateStrokes(record.strokes)
        let encoder = JSONEncoder()
        let locatorData = try encoder.encode(record.locator)
        let layoutData = try encoder.encode(record.layout)
        let normalizedTenantId = tenantId.flatMap { $0.isEmpty ? nil : $0 } ?? record.syncedTenantId

        let targetId = record.id
        let predicate = #Predicate<InkAnnotation> { $0.annotationId == targetId }
        var descriptor = FetchDescriptor<InkAnnotation>(predicate: predicate)
        descriptor.fetchLimit = 1

        let resolvedFingerprintKey = resolveFingerprintKey(
            in: context,
            existingKey: record.bookFingerprintKey,
            bookId: record.bookId,
            fileSha256: record.fileSha256,
            lookup: lookup
        )

        // A page's rows come from its lookup (one fetch per batch, task 0142).
        let found: InkAnnotation?
        if let lookup {
            found = lookup.inkRow(targetId)
        } else {
            found = try InkPullLookup.fetch(descriptor, in: context).first
        }
        if let existing = found {
            existing.hasSynced = true
            if let normalizedTenantId {
                existing.syncedTenantId = normalizedTenantId
            }
            if !forceOverwrite && max(existing.rev, existing.serverBaselineRev) >= record.rev {
                return
            }
            existing.bookId = record.bookId
            if !resolvedFingerprintKey.isEmpty {
                existing.bookFingerprintKey = resolvedFingerprintKey
            }
            existing.fileSha256 = record.fileSha256 ?? existing.fileSha256
            existing.locatorData = locatorData
            existing.color = record.color
            existing.opacity = record.opacity
            existing.width = record.width
            existing.strokesData = strokesData
            existing.layoutData = layoutData
            existing.clientData = record.clientData
            existing.rev = record.rev
            existing.serverBaselineRev = record.rev
            existing.serverBaselineDeleted = record.deleted
            existing.tombstoned = record.deleted
            existing.updatedAt = record.updatedAt
        } else {
            let model = InkAnnotation(
                annotationId: record.id,
                bookId: record.bookId,
                bookFingerprintKey: resolvedFingerprintKey,
                fileSha256: record.fileSha256,
                locatorData: locatorData,
                color: record.color,
                opacity: record.opacity,
                width: record.width,
                strokesData: strokesData,
                layoutData: layoutData,
                clientData: record.clientData,
                rev: record.rev,
                serverBaselineRev: record.rev,
                serverBaselineDeleted: record.deleted,
                hasSynced: true,
                syncedTenantId: normalizedTenantId,
                tombstoned: record.deleted,
                clientCreatedAt: record.clientCreatedAt,
                createdAt: record.createdAt,
                updatedAt: record.updatedAt
            )
            context.insert(model)
            lookup?.didInsert(model)
        }
    }

    /// Updates the tracked server baseline metadata on a local row that has
    /// pending outbox operations, preserving its uncommitted local payload/deletion
    /// (findings #4 and #5). When `rebaseRev` is `true` (epoch change), also
    /// rebases `existing.rev` to the new epoch's baseline so subsequent writes
    /// and pull comparisons never retain old-epoch revisions.
    func recordServerBaseline(
        for existing: InkAnnotation,
        from serverRecord: InkAnnotationRecord,
        forceBaselineRev: Bool,
        rebaseRev: Bool = false,
        tenantId: String? = nil,
        lookup: InkPullLookup? = nil,
        in context: ModelContext
    ) {
        let normalizedTenantId = tenantId.flatMap { $0.isEmpty ? nil : $0 } ?? serverRecord.syncedTenantId
        existing.hasSynced = true
        if let normalizedTenantId {
            existing.syncedTenantId = normalizedTenantId
        }
        if forceBaselineRev || serverRecord.rev >= existing.serverBaselineRev {
            existing.serverBaselineRev = serverRecord.rev
            existing.serverBaselineDeleted = serverRecord.deleted
        }
        if rebaseRev {
            existing.rev = serverRecord.rev
        }
        if !serverRecord.bookId.isEmpty {
            existing.bookId = serverRecord.bookId
        }
        if let sha = serverRecord.fileSha256, !sha.isEmpty, (existing.fileSha256 ?? "").isEmpty {
            existing.fileSha256 = sha
        }
        let resolvedFP = resolveFingerprintKey(
            in: context,
            existingKey: existing.bookFingerprintKey,
            bookId: serverRecord.bookId,
            fileSha256: serverRecord.fileSha256 ?? existing.fileSha256,
            lookup: lookup
        )
        if !resolvedFP.isEmpty {
            existing.bookFingerprintKey = resolvedFP
        }
    }

    /// Applies an authoritative server tombstone to a local row (finding #8).
    func applyAuthoritativeTombstone(
        _ tombstone: (id: UUID, bookId: String?, rev: Int64),
        tenantId: String? = nil,
        existing prefetched: [InkAnnotation]? = nil,
        in context: ModelContext
    ) throws {
        let targetId = tombstone.id
        let pred = #Predicate<InkAnnotation> { $0.annotationId == targetId }
        // `prefetched` comes from `inkRows(ids:in:)`, one fetch per batch (task 0098).
        let rows = try prefetched ?? context.fetch(FetchDescriptor<InkAnnotation>(predicate: pred))
        for existing in rows {
            existing.tombstoned = true
            existing.rev = tombstone.rev
            existing.serverBaselineRev = tombstone.rev
            existing.serverBaselineDeleted = true
            existing.hasSynced = true
            if let tenantId, !tenantId.isEmpty {
                existing.syncedTenantId = tenantId
            }
            existing.strokesData = Data()
            existing.updatedAt = Date()
        }
    }

    /// Local ink rows for `ids`, grouped by annotation id, in ceil(n / 400) fetches
    /// (a per-id fetch made a large tombstone batch O(n) round trips; task 0098).
    func inkRows(ids: [UUID], in context: ModelContext) throws -> [UUID: [InkAnnotation]] {
        var result: [UUID: [InkAnnotation]] = [:]
        for start in stride(from: 0, to: ids.count, by: 400) {
            let chunk = Array(ids[start..<min(start + 400, ids.count)])
            let pred = #Predicate<InkAnnotation> { chunk.contains($0.annotationId) }
            for row in try context.fetch(FetchDescriptor<InkAnnotation>(predicate: pred)) {
                result[row.annotationId, default: []].append(row)
            }
        }
        return result
    }

    func resolveFingerprintKey(
        in context: ModelContext,
        existingKey: String,
        bookId: String,
        fileSha256: String?,
        lookup: InkPullLookup? = nil
    ) -> String {
        if !existingKey.isEmpty { return existingKey }
        let synced: [ShpindexSyncedBook]?
        if let lookup {
            synced = lookup.syncedBooks(in: context)
        } else {
            synced = try? InkPullLookup.fetch(FetchDescriptor<ShpindexSyncedBook>(), in: context)
        }
        if let synced {
            if let byId = synced.first(where: { $0.bookId == bookId }),
               let fp = byId.fingerprintKey, !fp.isEmpty {
                return fp
            }
            if let sha = fileSha256, !sha.isEmpty,
               let bySha = synced.first(where: { $0.fileSha256 == sha }),
               let fp = bySha.fingerprintKey, !fp.isEmpty {
                return fp
            }
        }
        return ""
    }

    func decodeInkRecord(_ row: InkAnnotation) -> InkAnnotationRecord? {
        let decoder = JSONDecoder()
        guard let locator = try? decoder.decode(InkLocator.self, from: row.locatorData),
              let layout = try? decoder.decode(InkLayout.self, from: row.layoutData) else {
            Self.inkLogger.error("Failed to decode InkAnnotation \(row.annotationId.uuidString, privacy: .public)")
            return nil
        }
        let strokes: [InkStroke]
        if row.tombstoned && row.strokesData.isEmpty {
            strokes = []
        } else if let decoded = try? decoder.decode([InkStroke].self, from: row.strokesData) {
            strokes = decoded
        } else {
            Self.inkLogger.error("Failed to decode strokes for InkAnnotation \(row.annotationId.uuidString, privacy: .public)")
            return nil
        }
        return InkAnnotationRecord(
            id: row.annotationId,
            bookId: row.bookId,
            bookFingerprintKey: row.bookFingerprintKey,
            fileSha256: row.fileSha256,
            locator: locator,
            color: row.color,
            opacity: row.opacity,
            width: row.width,
            strokes: strokes,
            layout: layout,
            clientData: row.clientData,
            rev: row.rev,
            serverBaselineRev: row.serverBaselineRev,
            serverBaselineDeleted: row.serverBaselineDeleted,
            hasSynced: row.hasSynced,
            syncedTenantId: row.syncedTenantId,
            deleted: row.tombstoned,
            clientCreatedAt: row.clientCreatedAt,
            createdAt: row.createdAt,
            updatedAt: row.updatedAt
        )
    }

    func decodeTeammateInkRecord(_ row: TeammateInkAnnotation) -> TeammateInkAnnotationRecord? {
        let decoder = JSONDecoder()
        guard let locator = try? decoder.decode(InkLocator.self, from: row.locatorData),
              let strokes = try? decoder.decode([InkStroke].self, from: row.strokesData),
              let layout = try? decoder.decode(InkLayout.self, from: row.layoutData) else {
            Self.inkLogger.error("Failed to decode TeammateInkAnnotation \(row.compositeKey, privacy: .public)")
            return nil
        }
        return TeammateInkAnnotationRecord(
            userId: row.userId,
            annotationId: row.annotationId,
            bookId: row.bookId,
            bookFingerprintKey: row.bookFingerprintKey,
            fileSha256: row.fileSha256,
            locator: locator,
            color: row.color,
            opacity: row.opacity,
            width: row.width,
            strokes: strokes,
            layout: layout,
            rev: row.rev,
            clientCreatedAt: row.clientCreatedAt,
            createdAt: row.createdAt,
            updatedAt: row.updatedAt
        )
    }

    func decodeOutboxRecord(_ entry: InkSyncOutboxEntry) -> InkOutboxOpRecord {
        let payload = entry.payloadData.flatMap { try? JSONDecoder().decode(InkOutboxUpsertPayload.self, from: $0) }
        return InkOutboxOpRecord(
            opId: entry.opId,
            annotationId: entry.annotationId,
            bookId: entry.bookId,
            bookFingerprintKey: entry.bookFingerprintKey,
            fileSha256: entry.fileSha256,
            action: InkOutboxAction(rawValue: entry.action) ?? .upsert,
            baseRev: entry.baseRev,
            payload: payload,
            createdAt: entry.createdAt,
            sequence: entry.sequence
        )
    }
}

/// Local ink rows, teammate ink rows and linked books for one pull or snapshot page,
/// fetched once per batch (ceil(n / 400) queries per kind, plus one for the books)
/// instead of once per row (task 0142). Rows inserted or deleted while the page is
/// applied are recorded here, so a later row with the same id sees them. Not
/// `Sendable`: it lives inside one actor method.
final class InkPullLookup {
    static let chunkSize = 400

    private var ink: [UUID: InkAnnotation] = [:]
    private var teammates: [String: TeammateInkAnnotation] = [:]
    private var books: [ShpindexSyncedBook]?

    init(inkIds: [UUID] = [], teammateKeys: [String] = [], in context: ModelContext) throws {
        let ids = Array(Set(inkIds))
        for start in stride(from: 0, to: ids.count, by: Self.chunkSize) {
            let chunk = Array(ids[start..<min(start + Self.chunkSize, ids.count)])
            let pred = #Predicate<InkAnnotation> { chunk.contains($0.annotationId) }
            for row in try Self.fetch(FetchDescriptor<InkAnnotation>(predicate: pred), in: context)
            where ink[row.annotationId] == nil {
                ink[row.annotationId] = row
            }
        }
        let keys = Array(Set(teammateKeys))
        for start in stride(from: 0, to: keys.count, by: Self.chunkSize) {
            let chunk = Array(keys[start..<min(start + Self.chunkSize, keys.count)])
            let pred = #Predicate<TeammateInkAnnotation> { chunk.contains($0.compositeKey) }
            for row in try Self.fetch(FetchDescriptor<TeammateInkAnnotation>(predicate: pred), in: context) {
                teammates[row.compositeKey] = row
            }
        }
    }

    func inkRow(_ id: UUID) -> InkAnnotation? { ink[id] }
    func didInsert(_ row: InkAnnotation) { ink[row.annotationId] = row }

    func teammateRow(_ key: String) -> TeammateInkAnnotation? { teammates[key] }
    func didInsert(_ row: TeammateInkAnnotation) { teammates[row.compositeKey] = row }
    func didDeleteTeammate(_ key: String) { teammates[key] = nil }
    func didDeleteTeammates(userId: String) { teammates = teammates.filter { $0.value.userId != userId } }

    /// The synced books, fetched on first use. A failed fetch reads as none, as the
    /// per-row lookup it replaces did.
    func syncedBooks(in context: ModelContext) -> [ShpindexSyncedBook] {
        if let books { return books }
        let fetched = (try? Self.fetch(FetchDescriptor<ShpindexSyncedBook>(), in: context)) ?? []
        books = fetched
        return fetched
    }

    /// Every fetch on the ink pull path goes through here, so tests can count them.
    static func fetch<T: PersistentModel>(_ descriptor: FetchDescriptor<T>, in context: ModelContext) throws -> [T] {
        #if DEBUG
        fetchCounter?.add()
        #endif
        return try context.fetch(descriptor)
    }

    #if DEBUG
    /// Set by tests around a pull to count the fetches the ink path issues.
    @TaskLocal static var fetchCounter: InkFetchCounter?
    #endif
}

#if DEBUG
final class InkFetchCounter: Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)
    var value: Int { count.withLock { $0 } }
    func add() { count.withLock { $0 += 1 } }
}
#endif
