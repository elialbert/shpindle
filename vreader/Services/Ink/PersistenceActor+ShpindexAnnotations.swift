// Purpose: Highlight, note and bookmark sync storage for Shpindex (task 0095):
// queue local creates, edits and deletes in the same save as the change (§16.1),
// claim ops for push with frozen bodies (§16.2), apply push results (§7.3, §8),
// apply pulled rows by id without local dedup (§16.4), create rows for books that
// arrive later, §9 resync handling, and the once-per-account backfill.
//
// @coordinates-with: ShpindexAnnotationSync.swift, ShpindexAnnotationState.swift,
//   PersistenceActor+Highlights.swift, PersistenceActor+Annotations.swift,
//   PersistenceActor+Bookmarks.swift, PersistenceActor+InkReconcile.swift

import Foundation
import os
import SwiftData

extension PersistenceActor: ShpindexAnnotationPersisting {

    private static let fullCreate = "*"
    private static let deleteMarker = "-"

    var annotationSyncLogger: Logger {
        Logger(subsystem: "com.elialbert.shpindle", category: "ShpindexAnnotationSync")
    }

    // MARK: - Enqueue (called inside the local mutation's context, before save)

    /// Records a local create or edit. A row the server has never seen is pushed
    /// as a full create; otherwise only `fields` are sent. Never throws into the
    /// caller's save: a queue failure is logged and the local change still lands.
    func queueAnnotationChange(
        id: UUID, kind: ShpindexAnnotationKind, book: Book?, fields: [String], in context: ModelContext
    ) {
        do {
            let state = try annotationState(id: id, in: context) ?? {
                let created = ShpindexAnnotationState(
                    annotationId: id, kind: kind.rawValue,
                    bookFingerprintKey: book?.fingerprintKey ?? "",
                    fileSha256: book?.fingerprint.contentSHA256
                )
                context.insert(created)
                return created
            }()
            if state.serverDeleted { return }
            if state.serverRev == 0 || state.dirtyFields == Self.fullCreate {
                state.dirtyFields = Self.fullCreate
            } else {
                state.dirtyFields = Self.join(Self.split(state.dirtyFields).union(fields))
            }
        } catch {
            annotationSyncLogger.error("Annotation queue failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Records a local delete. A row never pushed is forgotten; otherwise a delete
    /// op is queued (§8: a delete always wins).
    func queueAnnotationDelete(id: UUID, in context: ModelContext) {
        do {
            guard let state = try annotationState(id: id, in: context) else { return }
            if state.serverDeleted { return }
            if state.serverRev == 0 && state.inflightOpId == nil {
                context.delete(state)
                return
            }
            state.pendingDelete = true
            state.dirtyFields = ""
        } catch {
            annotationSyncLogger.error("Annotation delete queue failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Triggers the debounced sync after a queued change was saved.
    nonisolated func postShpindexAnnotationChange() {
        NotificationCenter.default.post(name: .shpindexAnnotationDidChange, object: nil)
    }

    // MARK: - Backfill

    func backfillAnnotationsIfNeeded() async throws -> Int? {
        let context = ModelContext(modelContainer)
        guard let owner = try context.fetch(FetchDescriptor<InkSyncState>()).first,
              owner.stateKey.hasPrefix("account:") else { return nil }
        let key = owner.stateKey
        let done = FetchDescriptor<ShpindexAnnotationBackfill>(predicate: #Predicate { $0.accountKey == key })
        if try context.fetchCount(done) > 0 { return nil }

        let tracked = Set(try context.fetch(FetchDescriptor<ShpindexAnnotationState>()).map(\.annotationId))
        var counts = ShpindexAnnotationKindCounts()
        func queue(_ id: UUID, _ kind: ShpindexAnnotationKind, _ book: Book?) {
            guard !tracked.contains(id), let book else { return }
            let state = ShpindexAnnotationState(
                annotationId: id, kind: kind.rawValue, bookFingerprintKey: book.fingerprintKey,
                fileSha256: book.fingerprint.contentSHA256
            )
            state.dirtyFields = Self.fullCreate
            context.insert(state)
            counts.add(kind, deleted: false)
        }
        for row in try context.fetch(FetchDescriptor<Highlight>()) { queue(row.highlightId, .highlight, row.book) }
        for row in try context.fetch(FetchDescriptor<AnnotationNote>()) { queue(row.annotationId, .note, row.book) }
        for row in try context.fetch(FetchDescriptor<Bookmark>()) { queue(row.bookmarkId, .bookmark, row.book) }
        context.insert(ShpindexAnnotationBackfill(accountKey: key, queued: counts.total))
        try context.save()
        annotationSyncLogger.notice(
            "Annotation backfill: queued \(counts.total, privacy: .public) (\(counts.logDescription, privacy: .public)) for this account"
        )
        return counts.total
    }

    // MARK: - Claim (§7.3, §16.2)

    func claimAnnotationOpsForPush(
        excluding: Set<UUID>, maxCount: Int, maxBytes: Int
    ) async throws -> [ShpindexAnnotationPushRecord] {
        let context = ModelContext(modelContainer)
        let states = try context.fetch(FetchDescriptor<ShpindexAnnotationState>(
            sortBy: [SortDescriptor(\.createdAt)]
        ))
        let books = try context.fetch(FetchDescriptor<ShpindexSyncedBook>()).filter { !$0.purged }
        var records: [ShpindexAnnotationPushRecord] = []
        var bytes = 0

        for state in states where !excluding.contains(state.annotationId) {
            guard state.inflightOpId != nil || state.pendingDelete || !state.dirtyFields.isEmpty,
                  let kind = ShpindexAnnotationKind(rawValue: state.kind) else { continue }
            if state.serverDeleted && state.inflightOpId == nil {
                state.dirtyFields = ""
                state.pendingDelete = false
                continue
            }
            guard let bookId = linkedBookId(for: state, books: books) else { continue }

            if let opId = state.inflightOpId, let body = state.inflightBody {
                records.append(.init(
                    opId: opId, annotationId: state.annotationId, kind: kind,
                    isDelete: state.inflightFields == Self.deleteMarker, body: body
                ))
            } else if let built = try buildOp(for: state, kind: kind, bookId: bookId, in: context) {
                state.inflightOpId = built.opId
                state.inflightBody = built.body
                state.inflightFields = built.fields
                state.dirtyFields = ""
                if built.isDelete { state.pendingDelete = false }
                records.append(.init(
                    opId: built.opId, annotationId: state.annotationId, kind: kind,
                    isDelete: built.isDelete, body: built.body
                ))
            } else {
                continue
            }
            bytes += records.last?.body.count ?? 0
            if records.count >= maxCount || bytes >= maxBytes { break }
        }
        if context.hasChanges { try context.save() }
        return records
    }

    private func buildOp(
        for state: ShpindexAnnotationState, kind: ShpindexAnnotationKind, bookId: String, in context: ModelContext
    ) throws -> (opId: UUID, body: Data, fields: String, isDelete: Bool)? {
        let opId = UUID()
        var op: [String: Any] = [
            "op_id": opId.uuidString.lowercased(), "type": "annotation",
            "id": state.annotationId.uuidString.lowercased(), "base_rev": state.serverRev,
        ]
        if state.pendingDelete {
            op["action"] = "delete"
            guard let body = ShpindexAnnotationLocator.serialize(op) else { return nil }
            return (opId, body, Self.deleteMarker, true)
        }

        guard let local = try localValues(id: state.annotationId, kind: kind, in: context) else {
            // The local row is gone without a delete (e.g. its book was removed): nothing to send.
            state.dirtyFields = ""
            return nil
        }
        let create = state.serverRev == 0
        // A full create, or an edit made while the create was still in flight ("*"),
        // sends every mutable field.
        let dirty = Self.split(state.dirtyFields)
        let names = create || dirty.contains(Self.fullCreate) ? Set(kind.mutableFields) : dirty
        var fields: [String: Any] = [:]
        for name in names where kind.mutableFields.contains(name) {
            switch name {
            case "color": fields["color"] = String(local.color?.prefix(32) ?? "yellow")
            case "note":
                if let note = local.note { fields["note"] = Self.bounded(note) }
                else if kind == .highlight && !create { fields["note"] = NSNull() }
            case "title":
                if let title = local.title { fields["title"] = String(title.prefix(1024)) }
                else if !create { fields["title"] = NSNull() }
            default: break
            }
        }
        if create {
            guard let locator = ShpindexAnnotationLocator.encode(local.locator, quote: local.quote),
                  let locatorObject = try? JSONSerialization.jsonObject(with: locator) else {
                annotationSyncLogger.error("Annotation push: \(kind.rawValue, privacy: .public) has no locator the server accepts; skipped")
                state.dirtyFields = ""
                return nil
            }
            fields["kind"] = kind.rawValue
            fields["locator"] = locatorObject
            fields["client_created_at"] = ShpindexWireDate.format(local.createdAt)
            if let sha = state.fileSha256?.lowercased(), sha.count == 64,
               sha.allSatisfy({ $0.isHexDigit }) {
                fields["file_sha256"] = sha
            }
            if let clientData = ShpindexAnnotationLocator.clientData(anchor: local.anchor) {
                fields["client_data"] = clientData
            }
            op["book_id"] = bookId
        }
        guard !fields.isEmpty else {
            state.dirtyFields = ""
            return nil
        }
        op["action"] = "upsert"
        op["fields"] = fields
        guard let body = ShpindexAnnotationLocator.serialize(op) else { return nil }
        return (opId, body, Self.join(Set(fields.keys)), false)
    }

    // MARK: - Push results (§7.3, §8)

    func applyAnnotationPushOutcomes(_ outcomes: [ShpindexAnnotationPushOutcome]) async throws {
        let context = ModelContext(modelContainer)
        var changedLocal = false
        for outcome in outcomes {
            guard let state = try annotationState(id: outcome.annotationId, in: context),
                  state.inflightOpId == outcome.opId else { continue }
            let wasDelete = state.inflightFields == Self.deleteMarker
            switch outcome.status {
            case "applied":
                if let bookId = outcome.bookId { state.serverBookId = bookId }
                if wasDelete {
                    state.serverDeleted = true
                    state.serverData = nil
                    changedLocal = try deleteLocalRow(id: state.annotationId, in: context) || changedLocal
                } else {
                    // Keep the server copy current, so a book removed from this device
                    // and downloaded again gets its annotations back.
                    state.serverData = Self.merging(pushedBody: state.inflightBody, into: state.serverData, kind: state.kind)
                }
                clearInflight(state)
                if let rev = outcome.rev { state.serverRev = max(state.serverRev, rev) }
            case "merged", "conflict":
                clearInflight(state)
                if let rev = outcome.rev { state.serverRev = max(state.serverRev, rev) }
                if let entity = outcome.entity {
                    changedLocal = try applyPulledRow(entity, snapshot: true, in: context) || changedLocal
                }
            case "gone":
                clearInflight(state)
                state.dirtyFields = ""
                state.pendingDelete = false
                state.serverDeleted = true
                state.serverData = nil
                changedLocal = try deleteLocalRow(id: state.annotationId, in: context) || changedLocal
            case "rejected":
                // §7.3: never retry unchanged. A later local edit queues a new op.
                clearInflight(state)
            default:
                continue // retry: resend the same op next sync.
            }
        }
        try context.save()
        if changedLocal { postPulledAnnotationChanges() }
    }

    func annotationQueueCounts() async throws -> ShpindexAnnotationQueueCounts {
        let context = ModelContext(modelContainer)
        let books = try context.fetch(FetchDescriptor<ShpindexSyncedBook>()).filter { !$0.purged }
        var counts = ShpindexAnnotationQueueCounts()
        for state in try context.fetch(FetchDescriptor<ShpindexAnnotationState>())
        where state.inflightOpId != nil || state.pendingDelete || !state.dirtyFields.isEmpty {
            counts.pending += 1
            if linkedBookId(for: state, books: books) == nil { counts.waitingForBook += 1 }
        }
        return counts
    }

    // MARK: - Pull application (called inside the reconcile contexts)

    /// Applies pulled highlight/note/bookmark rows and annotation tombstones.
    /// Returns true when a local row changed (the reader re-renders).
    @discardableResult
    func applyPulledAnnotations(
        _ rows: [ShpindexPulledAnnotation], snapshot: Bool, in context: ModelContext
    ) throws -> Bool {
        guard !rows.isEmpty else { return false }
        var changed = false
        for row in rows {
            changed = try applyPulledRow(row, snapshot: snapshot, in: context) || changed
        }
        changed = try materializePendingAnnotations(in: context) || changed
        return changed
    }

    private func applyPulledRow(
        _ row: ShpindexPulledAnnotation, snapshot: Bool, in context: ModelContext
    ) throws -> Bool {
        if row.deleted {
            let existing = try annotationState(id: row.id, in: context)
            let localKind = try localKind(id: row.id, in: context)
            guard existing != nil || localKind != nil else { return false } // ink or unknown
            let state = existing ?? {
                let created = ShpindexAnnotationState(
                    annotationId: row.id, kind: localKind?.rawValue ?? "", bookFingerprintKey: "", fileSha256: nil
                )
                context.insert(created)
                return created
            }()
            if !snapshot, state.serverDeleted, state.serverRev >= row.rev { return false }
            state.serverRev = max(state.serverRev, row.rev)
            state.serverDeleted = true
            state.serverData = nil
            state.dirtyFields = ""
            state.pendingDelete = false
            return try deleteLocalRow(id: row.id, in: context)
        }

        guard let kind = row.kind, let fields = ShpindexAnnotationFields(payload: row.payload) else { return false }
        let state = try annotationState(id: row.id, in: context) ?? {
            let created = ShpindexAnnotationState(
                annotationId: row.id, kind: kind.rawValue, bookFingerprintKey: "", fileSha256: fields.fileSha256
            )
            context.insert(created)
            return created
        }()
        if !snapshot, state.serverRev >= row.rev, !state.serverDeleted { return false }
        state.serverRev = row.rev
        state.serverDeleted = false
        state.serverData = row.payload
        state.serverBookId = row.bookId ?? state.serverBookId
        if state.fileSha256 == nil { state.fileSha256 = fields.fileSha256 }
        if Self.isDeleting(state) { return false } // §16.4: keep a pending delete deleted.

        let protected = Self.split(state.dirtyFields).union(Self.split(state.inflightFields))
        if protected.contains(Self.fullCreate) { return false }
        return try updateLocalRow(id: row.id, kind: kind, fields: fields, protected: protected, in: context)
    }

    /// Creates local rows for live server annotations that have none on this device
    /// and whose book is now here (pulled before the download, or the book was
    /// removed and downloaded again).
    @discardableResult
    func materializePendingAnnotations(in context: ModelContext) throws -> Bool {
        let live = FetchDescriptor<ShpindexAnnotationState>(
            predicate: #Predicate { !$0.serverDeleted && !$0.pendingDelete }
        )
        let candidates = try context.fetch(live).filter { $0.serverData != nil && !Self.isDeleting($0) }
        guard !candidates.isEmpty else { return false }
        var highlightIds = FetchDescriptor<Highlight>()
        highlightIds.propertiesToFetch = [\.highlightId]
        var noteIds = FetchDescriptor<AnnotationNote>()
        noteIds.propertiesToFetch = [\.annotationId]
        var bookmarkIds = FetchDescriptor<Bookmark>()
        bookmarkIds.propertiesToFetch = [\.bookmarkId]
        var localIds = Set(try context.fetch(highlightIds).map(\.highlightId))
        localIds.formUnion(try context.fetch(noteIds).map(\.annotationId))
        localIds.formUnion(try context.fetch(bookmarkIds).map(\.bookmarkId))
        let missing = candidates.filter { !localIds.contains($0.annotationId) }
        guard !missing.isEmpty else { return false }
        let books = try context.fetch(FetchDescriptor<ShpindexSyncedBook>())
        var changed = false
        for state in missing {
            guard let kind = ShpindexAnnotationKind(rawValue: state.kind),
                  let fields = ShpindexAnnotationFields(payload: state.serverData),
                  let book = try localBook(for: state, books: books, in: context),
                  let locatorData = fields.locator,
                  let locator = ShpindexAnnotationLocator.decode(locatorData, fingerprint: book.fingerprint)
            else { continue }
            let created = fields.clientCreatedAt ?? Date()
            switch kind {
            case .highlight:
                let quote = locator.textQuote ?? ""
                let highlight = Highlight(
                    highlightId: state.annotationId, locator: locator, selectedText: quote,
                    color: fields.color ?? "yellow", note: fields.note, anchor: fields.anchor, createdAt: created
                )
                highlight.book = book
                context.insert(highlight)
            case .note:
                guard let content = fields.note, !content.isEmpty else { continue }
                let note = AnnotationNote(annotationId: state.annotationId, locator: locator, content: content, createdAt: created)
                note.book = book
                context.insert(note)
            case .bookmark:
                let bookmark = Bookmark(bookmarkId: state.annotationId, locator: locator, title: fields.title, createdAt: created)
                bookmark.book = book
                context.insert(bookmark)
            }
            state.bookFingerprintKey = book.fingerprintKey
            changed = true
        }
        return changed
    }

    /// Posts the reader refresh signals after pulled rows changed local annotations.
    nonisolated func postPulledAnnotationChanges() {
        NotificationCenter.default.post(name: .readerAnnotationsDidChange, object: nil)
        NotificationCenter.default.post(name: .readerHighlightsDidImport, object: nil)
    }

    // MARK: - §9 resyncs

    /// `pruned`: delete synced rows the snapshot no longer has, unless they have local changes.
    func sweepAnnotationsUnseen(in snapshot: Set<UUID>, in context: ModelContext) throws -> Bool {
        var changed = false
        for state in try context.fetch(FetchDescriptor<ShpindexAnnotationState>())
        where state.serverRev > 0 && !state.serverDeleted && !snapshot.contains(state.annotationId)
            && state.dirtyFields.isEmpty && !state.pendingDelete && state.inflightOpId == nil {
            changed = try deleteLocalRow(id: state.annotationId, in: context) || changed
            context.delete(state)
        }
        return changed
    }

    /// `epoch_changed`: old op ids are dropped and their changes re-queued with fresh
    /// ids; rows the restored server lost are pushed again as creates (base_rev 0).
    func rebaseAnnotationStatesForEpochChange(seen: Set<UUID>, in context: ModelContext) throws {
        for state in try context.fetch(FetchDescriptor<ShpindexAnnotationState>()) {
            if state.inflightOpId != nil {
                let fields = state.inflightFields
                clearInflight(state)
                if fields == Self.deleteMarker {
                    state.pendingDelete = true
                } else if state.dirtyFields != Self.fullCreate {
                    state.dirtyFields = Self.join(Self.split(state.dirtyFields).union(Self.split(fields)))
                }
            }
            guard !seen.contains(state.annotationId) else { continue }
            state.serverRev = 0
            state.serverDeleted = false
            if state.pendingDelete {
                context.delete(state) // Nothing left on the server to delete.
            } else if try localKind(id: state.annotationId, in: context) != nil {
                state.dirtyFields = Self.fullCreate
            } else {
                context.delete(state) // A server row this device never had locally: gone with the restore.
            }
        }
    }

    /// Tenant change: forget sync state for evicted books and for rows the new tenant
    /// does not have, so they are never uploaded into the new tenant. Local rows stay.
    func evictAnnotationStates(bookIds: Set<String>, seen: Set<UUID>, in context: ModelContext) throws {
        for state in try context.fetch(FetchDescriptor<ShpindexAnnotationState>()) {
            let evictedBook = state.serverBookId.map { bookIds.contains($0) } ?? false
            let unseenSynced = state.serverRev > 0 && !seen.contains(state.annotationId)
            if evictedBook || unseenSynced { context.delete(state) }
        }
    }

    func deleteAllAnnotationSyncState(in context: ModelContext) throws {
        for state in try context.fetch(FetchDescriptor<ShpindexAnnotationState>()) { context.delete(state) }
        for row in try context.fetch(FetchDescriptor<ShpindexAnnotationBackfill>()) { context.delete(row) }
    }

    // MARK: - Helpers

    private struct LocalValues {
        let locator: Locator
        let quote: String?
        let color: String?
        let note: String?
        let title: String?
        let anchor: AnnotationAnchor?
        let createdAt: Date
    }

    private func annotationState(id: UUID, in context: ModelContext) throws -> ShpindexAnnotationState? {
        var descriptor = FetchDescriptor<ShpindexAnnotationState>(predicate: #Predicate { $0.annotationId == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func highlightRow(_ id: UUID, in context: ModelContext) throws -> Highlight? {
        var descriptor = FetchDescriptor<Highlight>(predicate: #Predicate { $0.highlightId == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func noteRow(_ id: UUID, in context: ModelContext) throws -> AnnotationNote? {
        var descriptor = FetchDescriptor<AnnotationNote>(predicate: #Predicate { $0.annotationId == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func bookmarkRow(_ id: UUID, in context: ModelContext) throws -> Bookmark? {
        var descriptor = FetchDescriptor<Bookmark>(predicate: #Predicate { $0.bookmarkId == id })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func localKind(id: UUID, in context: ModelContext) throws -> ShpindexAnnotationKind? {
        if try highlightRow(id, in: context) != nil { return .highlight }
        if try noteRow(id, in: context) != nil { return .note }
        if try bookmarkRow(id, in: context) != nil { return .bookmark }
        return nil
    }

    private func localValues(id: UUID, kind: ShpindexAnnotationKind, in context: ModelContext) throws -> LocalValues? {
        switch kind {
        case .highlight:
            guard let row = try highlightRow(id, in: context) else { return nil }
            let quote = row.selectedText.isEmpty ? (row.locator.textQuote ?? "") : row.selectedText
            return LocalValues(
                locator: row.locator, quote: quote, color: row.color, note: row.note, title: nil,
                anchor: row.anchor, createdAt: row.createdAt
            )
        case .note:
            guard let row = try noteRow(id, in: context) else { return nil }
            return LocalValues(
                locator: row.locator, quote: nil, color: nil, note: row.content, title: nil,
                anchor: nil, createdAt: row.createdAt
            )
        case .bookmark:
            guard let row = try bookmarkRow(id, in: context) else { return nil }
            return LocalValues(
                locator: row.locator, quote: nil, color: nil, note: nil, title: row.title,
                anchor: nil, createdAt: row.createdAt
            )
        }
    }

    private func updateLocalRow(
        id: UUID, kind: ShpindexAnnotationKind, fields: ShpindexAnnotationFields,
        protected: Set<String>, in context: ModelContext
    ) throws -> Bool {
        var changed = false
        switch kind {
        case .highlight:
            guard let row = try highlightRow(id, in: context) else { return false }
            if !protected.contains("color"), let color = fields.color, color != row.color {
                row.color = color
                changed = true
            }
            if !protected.contains("note"), fields.hasNote, fields.note != row.note {
                row.note = fields.note
                changed = true
            }
            if changed { row.updatedAt = Date() }
        case .note:
            guard let row = try noteRow(id, in: context) else { return false }
            if !protected.contains("note"), let note = fields.note, !note.isEmpty, note != row.content {
                row.content = note
                row.updatedAt = Date()
                changed = true
            }
        case .bookmark:
            guard let row = try bookmarkRow(id, in: context) else { return false }
            if !protected.contains("title"), fields.hasTitle, fields.title != row.title {
                row.title = fields.title
                row.updatedAt = Date()
                changed = true
            }
        }
        return changed
    }

    @discardableResult
    private func deleteLocalRow(id: UUID, in context: ModelContext) throws -> Bool {
        if let row = try highlightRow(id, in: context) { context.delete(row); return true }
        if let row = try noteRow(id, in: context) { context.delete(row); return true }
        if let row = try bookmarkRow(id, in: context) { context.delete(row); return true }
        return false
    }

    /// A delete is queued or in flight: the row must stay deleted locally.
    private static func isDeleting(_ state: ShpindexAnnotationState) -> Bool {
        state.pendingDelete || state.inflightFields == deleteMarker
    }

    private func clearInflight(_ state: ShpindexAnnotationState) {
        state.inflightOpId = nil
        state.inflightBody = nil
        state.inflightFields = ""
    }

    /// The server `book_id` this annotation's book is linked to, or nil when not linked yet.
    private func linkedBookId(for state: ShpindexAnnotationState, books: [ShpindexSyncedBook]) -> String? {
        if let id = state.serverBookId, books.contains(where: { $0.bookId == id }) { return id }
        if !state.bookFingerprintKey.isEmpty,
           let match = books.first(where: { $0.fingerprintKey == state.bookFingerprintKey }) {
            return match.bookId
        }
        if let sha = state.fileSha256, !sha.isEmpty,
           let match = books.first(where: { $0.fileSha256?.lowercased() == sha.lowercased() }) {
            return match.bookId
        }
        return nil
    }

    private func localBook(
        for state: ShpindexAnnotationState, books: [ShpindexSyncedBook], in context: ModelContext
    ) throws -> Book? {
        var keys: [String] = []
        if let id = state.serverBookId, let linked = books.first(where: { $0.bookId == id && !$0.purged }),
           let key = linked.fingerprintKey { keys.append(key) }
        if !state.bookFingerprintKey.isEmpty { keys.append(state.bookFingerprintKey) }
        for key in keys {
            var descriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.fingerprintKey == key })
            descriptor.fetchLimit = 1
            if let book = try context.fetch(descriptor).first { return book }
        }
        return nil
    }

    /// The server copy after an applied push: the pushed fields over the previous copy.
    private static func merging(pushedBody body: Data?, into previous: Data?, kind: String) -> Data? {
        guard let body, let op = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let fields = op["fields"] as? [String: Any] else { return previous }
        var object = previous.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
        object["kind"] = kind
        if let bookId = op["book_id"] { object["book_id"] = bookId }
        for (key, value) in fields { object[key] = value }
        guard let data = ShpindexAnnotationLocator.serialize(object),
              data.count <= ShpindexPulledAnnotation.maxPayloadBytes else { return previous }
        return data
    }

    private static func bounded(_ note: String) -> String {
        ShpindexAnnotationLocator.truncated(note, maxBytes: 64 * 1024)
    }

    private static func split(_ value: String) -> Set<String> {
        Set(value.split(separator: ",").map(String.init))
    }

    private static func join(_ values: Set<String>) -> String {
        values.sorted().joined(separator: ",")
    }
}
