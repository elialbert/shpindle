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
    /// In `dirtyFields`: the next op for this row is sent with `base_rev` 0 (§9
    /// `epoch_changed`: the restored server's revisions mean nothing to old edits).
    /// One-shot: cleared with the dirty fields when the op is built. Never a field name.
    static let baseRevZeroMarker = "^0"

    var annotationSyncLogger: TailLogger {
        TailLogger(subsystem: "com.elialbert.shpindle", category: "ShpindexAnnotationSync")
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
            // Keep a pending epoch rebase: the delete must still go with base_rev 0.
            state.dirtyFields = Self.split(state.dirtyFields).contains(Self.baseRevZeroMarker) ? Self.baseRevZeroMarker : ""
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
        try await claimAnnotationOpsForPush(
            excluding: excluding, maxCount: maxCount, maxBytes: maxBytes,
            readContainer: { await Self.readEPUBContainer(fingerprintKey: $0) }
        )
    }

    /// Claims in two steps so nothing can interleave between reading the pending
    /// states and saving the claim (task 0100): the actor may run other calls at any
    /// `await`, and a local edit or delete saved during one would be overwritten by
    /// this claim's stale states. The EPUB container reads (legacy href conversion)
    /// are awaited first; the read-build-save pass that follows never suspends. A
    /// create whose book was not read yet sends the pass back for that read.
    func claimAnnotationOpsForPush(
        excluding: Set<UUID>, maxCount: Int, maxBytes: Int,
        readContainer: @Sendable (_ fingerprintKey: String) async -> ShpindexEPUBContainerInfo?
    ) async throws -> [ShpindexAnnotationPushRecord] {
        var containers: [String: ShpindexEPUBContainerInfo?] = [:]
        for attempt in 0..<3 {
            switch try claimPendingOps(
                excluding: excluding, maxCount: maxCount, maxBytes: maxBytes,
                containers: containers, skipUnread: attempt == 2
            ) {
            case .claimed(let records):
                return records
            case .needsContainers(let keys):
                for key in keys where !containers.keys.contains(key) {
                    containers[key] = await readContainer(key)
                }
            }
        }
        return [] // Unreachable: the last attempt skips unread books instead of asking.
    }

    #if DEBUG
    /// Runs one claim pass (containers for `containerKeys` count as read) and returns
    /// how many ops it claimed and how many fetches it took (task 0172).
    func countedFetchesClaimingAnnotationOps(
        maxCount: Int, containerKeys: Set<String>
    ) throws -> (records: Int, fetches: Int) {
        var fetches = 0
        let containers = Dictionary(uniqueKeysWithValues: containerKeys.map { ($0, ShpindexEPUBContainerInfo?.none) })
        let pass = try claimPendingOps(
            excluding: [], maxCount: maxCount, maxBytes: .max, containers: containers, skipUnread: true,
            reportFetches: { fetches = $0 }
        )
        guard case .claimed(let records) = pass else { return (0, fetches) }
        return (records.count, fetches)
    }
    #endif

    private enum ClaimPass {
        case claimed([ShpindexAnnotationPushRecord])
        /// EPUBs whose container must be read before the claim; nothing was saved.
        case needsContainers(Set<String>)
    }

    /// One claim pass with no suspension point between its fetch and its save.
    /// With `skipUnread`, creates on books not in `containers` stay queued.
    private func claimPendingOps(
        excluding: Set<UUID>, maxCount: Int, maxBytes: Int,
        containers: [String: ShpindexEPUBContainerInfo?], skipUnread: Bool,
        reportFetches: ((Int) -> Void)? = nil
    ) throws -> ClaimPass {
        let context = ModelContext(modelContainer)
        // A pass sent back for container reads is discarded unsaved; it must never
        // autosave its half-built claim (task 0105).
        context.autosaveEnabled = false
        // Every fetch goes through one lookup, so a pass costs a constant number of
        // fetches per chunk of states instead of one per row (task 0172).
        let lookup = ShpindexAnnotationBatchLookup()
        defer { reportFetches?(lookup.fetches) }
        // Only states with something to push: each of the (up to 8) push rounds of a
        // sync must not re-read every synced state (task 0098).
        let states = try lookup.fetch(Self.pendingStatesDescriptor(sorted: true), in: context)
        let books = try lookup.fetch(FetchDescriptor<ShpindexSyncedBook>(), in: context).filter { !$0.purged }
        var records: [ShpindexAnnotationPushRecord] = []
        var bytes = 0
        var unread: Set<String> = []
        var prefetchedUpTo = 0

        for (index, state) in states.enumerated() where !excluding.contains(state.annotationId) {
            if index >= prefetchedUpTo {
                // The local rows of the next chunk of states that build a new op, in one go.
                prefetchedUpTo = min(index + ShpindexAnnotationBatchLookup.chunkSize, states.count)
                let ids = states[index..<prefetchedUpTo].filter {
                    !excluding.contains($0.annotationId) && $0.inflightOpId == nil
                        && !$0.pendingDelete && !$0.serverDeleted && !$0.dirtyFields.isEmpty
                }.map(\.annotationId)
                try lookup.loadLocalRows(ids: ids, in: context)
            }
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
            } else {
                switch buildOp(for: state, kind: kind, bookId: bookId, containers: containers, lookup: lookup) {
                case .op(let built):
                    state.inflightOpId = built.opId
                    state.inflightBody = built.body
                    state.inflightFields = built.fields
                    state.dirtyFields = ""
                    if built.isDelete { state.pendingDelete = false }
                    records.append(.init(
                        opId: built.opId, annotationId: state.annotationId, kind: kind,
                        isDelete: built.isDelete, body: built.body
                    ))
                case .nothing:
                    continue
                case .needsContainer(let key):
                    if !skipUnread { unread.insert(key) }
                    continue
                }
            }
            bytes += records.last?.body.count ?? 0
            if records.count >= maxCount || bytes >= maxBytes { break }
        }
        // Discard this pass unsaved: the next one starts from fresh states.
        if !unread.isEmpty { return .needsContainers(unread) }
        if context.hasChanges { try context.save() }
        return .claimed(records)
    }

    /// States with a create, edit or delete still to send or awaiting an answer.
    static func pendingStatesDescriptor(sorted: Bool = false) -> FetchDescriptor<ShpindexAnnotationState> {
        let predicate = #Predicate<ShpindexAnnotationState> {
            $0.inflightOpId != nil || $0.pendingDelete || $0.dirtyFields != ""
        }
        return FetchDescriptor<ShpindexAnnotationState>(
            predicate: predicate, sortBy: sorted ? [SortDescriptor(\.createdAt)] : []
        )
    }

    private struct BuiltOp {
        let opId: UUID
        let body: Data
        let fields: String
        let isDelete: Bool
    }

    private enum BuildResult {
        case op(BuiltOp)
        case nothing
        /// A create on an EPUB whose container has not been read yet; nothing changed.
        case needsContainer(String)
    }

    private func buildOp(
        for state: ShpindexAnnotationState, kind: ShpindexAnnotationKind, bookId: String,
        containers: [String: ShpindexEPUBContainerInfo?], lookup: ShpindexAnnotationBatchLookup
    ) -> BuildResult {
        let opId = UUID()
        let dirty = Self.split(state.dirtyFields)
        let baseRev = dirty.contains(Self.baseRevZeroMarker) ? 0 : state.serverRev
        var op: [String: Any] = [
            "op_id": opId.uuidString.lowercased(), "type": "annotation",
            "id": state.annotationId.uuidString.lowercased(), "base_rev": baseRev,
        ]
        if state.pendingDelete {
            op["action"] = "delete"
            guard let body = ShpindexAnnotationLocator.serialize(op) else { return .nothing }
            return .op(BuiltOp(opId: opId, body: body, fields: Self.deleteMarker, isDelete: true))
        }

        guard let local = localValues(id: state.annotationId, kind: kind, lookup: lookup) else {
            // The local row is gone without a delete (e.g. its book was removed): nothing to send.
            state.dirtyFields = ""
            return .nothing
        }
        let create = state.serverRev == 0
        // Checked before any change to `state`, so a pass sent back for the read is clean.
        var container: ShpindexEPUBContainerInfo?
        if create, local.locator.bookFingerprint.format == .epub {
            let key = local.locator.bookFingerprint.canonicalKey
            guard let read = containers[key] else { return .needsContainer(key) }
            container = read
        }
        // A full create, or an edit made while the create was still in flight ("*"),
        // sends every mutable field.
        let names = create || dirty.contains(Self.fullCreate) ? Set(kind.mutableFields) : dirty
        var fields: [String: Any] = [:]
        for name in names where kind.mutableFields.contains(name) {
            switch name {
            case "color": fields["color"] = String(local.color?.prefix(32) ?? "yellow")
            case "note":
                if let note = local.note { fields["note"] = bounded(note, id: state.annotationId) }
                else if kind == .highlight && !create { fields["note"] = NSNull() }
            case "title":
                if let title = local.title { fields["title"] = String(title.prefix(1024)) }
                else if !create { fields["title"] = NSNull() }
            default: break
            }
        }
        if create {
            guard let locator = ShpindexAnnotationLocator.encode(
                      local.locator, quote: local.quote,
                      opfDirectory: container?.opfDirectory, containerEntries: container?.entries ?? []
                  ),
                  let locatorObject = try? JSONSerialization.jsonObject(with: locator) else {
                annotationSyncLogger.error("Annotation push: \(kind.rawValue, privacy: .public) has no locator the server accepts; skipped")
                state.dirtyFields = ""
                return .nothing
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
            // Task 0227: immutable on the server, so only a create carries it.
            if kind == .highlight, let replyTo = lookup.replyLinks[state.annotationId] {
                fields["reply_to"] = replyTo.wireObject
            }
            op["book_id"] = bookId
        }
        guard !fields.isEmpty else {
            state.dirtyFields = ""
            return .nothing
        }
        op["action"] = "upsert"
        op["fields"] = fields
        guard let body = ShpindexAnnotationLocator.serialize(op) else { return .nothing }
        return .op(BuiltOp(opId: opId, body: body, fields: Self.join(Set(fields.keys)), isDelete: false))
    }

    // MARK: - Push results (§7.3, §8)

    func applyAnnotationPushOutcomes(_ outcomes: [ShpindexAnnotationPushOutcome]) async throws {
        let context = ModelContext(modelContainer)
        var changedLocal = false
        let lookup = try ShpindexAnnotationBatchLookup(ids: outcomes.map(\.annotationId), in: context)
        for outcome in outcomes {
            guard let state = lookup.states[outcome.annotationId],
                  state.inflightOpId == outcome.opId else { continue }
            let wasDelete = state.inflightFields == Self.deleteMarker
            switch outcome.status {
            case "applied":
                if let bookId = outcome.bookId { state.serverBookId = bookId }
                if wasDelete {
                    state.serverDeleted = true
                    state.serverData = nil
                    changedLocal = deleteLocalRow(id: state.annotationId, lookup: lookup, in: context) || changedLocal
                } else {
                    // Keep the server copy current, so a book removed from this device
                    // and downloaded again gets its annotations back.
                    state.serverData = Self.merging(pushedBody: state.inflightBody, into: state.serverData, kind: state.kind)
                }
                clearInflight(state)
                if let rev = outcome.rev { state.serverRev = max(state.serverRev, rev) }
            case "merged", "conflict":
                if let rev = outcome.rev { state.serverRev = max(state.serverRev, rev) }
                if wasDelete {
                    // Apply the server row first: while the delete is still in flight it
                    // is recognised (`isDeleting`), so the answer cannot resurrect the row.
                    if let entity = outcome.entity {
                        changedLocal = try applyPulledRow(entity, snapshot: true, lookup: lookup, in: context) || changedLocal
                    }
                    clearInflight(state)
                    // §8: a delete always wins. Send it again against the new revision,
                    // unless the server row the answer carried is already deleted.
                    state.pendingDelete = !state.serverDeleted
                    state.dirtyFields = ""
                } else {
                    // Edits clear first: the server row then overwrites the fields it won.
                    clearInflight(state)
                    if let entity = outcome.entity {
                        changedLocal = try applyPulledRow(entity, snapshot: true, lookup: lookup, in: context) || changedLocal
                    }
                }
            case "gone":
                if state.serverRev == 0 {
                    annotationSyncLogger.notice(
                        "\(Self.goneOnCreateMessage(kind: state.kind, id: state.annotationId), privacy: .public)"
                    )
                }
                clearInflight(state)
                state.dirtyFields = ""
                state.pendingDelete = false
                state.serverDeleted = true
                state.serverData = nil
                changedLocal = deleteLocalRow(id: state.annotationId, lookup: lookup, in: context) || changedLocal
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
        for state in try context.fetch(Self.pendingStatesDescriptor()) {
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
        _ rows: [ShpindexPulledAnnotation], snapshot: Bool, in context: ModelContext,
        lookup providedLookup: ShpindexAnnotationBatchLookup? = nil
    ) throws -> Bool {
        guard !rows.isEmpty else { return false }
        var changed = false
        // States and local rows for the whole batch in a constant number of fetches
        // (task 0098); a per-row fetch made large snapshots O(n) round trips.
        let lookup = try providedLookup ?? ShpindexAnnotationBatchLookup(ids: rows.map(\.id), in: context)
        for row in rows {
            changed = try applyPulledRow(row, snapshot: snapshot, lookup: lookup, in: context) || changed
        }
        changed = try materializePendingAnnotations(in: context, lookup: lookup) || changed
        return changed
    }

    #if DEBUG
    /// Applies `rows` in a fresh context and returns how many fetches that took
    /// (tests assert it does not grow with the number of rows).
    func countedFetchesApplyingPulledAnnotations(_ rows: [ShpindexPulledAnnotation], snapshot: Bool) throws -> Int {
        let context = ModelContext(modelContainer)
        let lookup = try ShpindexAnnotationBatchLookup(ids: rows.map(\.id), in: context)
        _ = try applyPulledAnnotations(rows, snapshot: snapshot, in: context, lookup: lookup)
        try context.save()
        return lookup.fetches
    }
    #endif

    private func applyPulledRow(
        _ row: ShpindexPulledAnnotation, snapshot: Bool, lookup: ShpindexAnnotationBatchLookup, in context: ModelContext
    ) throws -> Bool {
        if row.deleted {
            let existing = lookup.states[row.id]
            let localKind = lookup.localKind(row.id)
            guard existing != nil || localKind != nil else { return false } // ink or unknown
            let state = existing ?? {
                let created = ShpindexAnnotationState(
                    annotationId: row.id, kind: localKind?.rawValue ?? "", bookFingerprintKey: "", fileSha256: nil
                )
                context.insert(created)
                lookup.states[row.id] = created
                return created
            }()
            if !snapshot, state.serverDeleted, state.serverRev >= row.rev { return false }
            state.serverRev = max(state.serverRev, row.rev)
            state.serverDeleted = true
            state.serverData = nil
            state.dirtyFields = ""
            state.pendingDelete = false
            return deleteLocalRow(id: row.id, lookup: lookup, in: context)
        }

        guard let kind = row.kind, let fields = ShpindexAnnotationFields(payload: row.payload) else { return false }
        let state = lookup.states[row.id] ?? {
            let created = ShpindexAnnotationState(
                annotationId: row.id, kind: kind.rawValue, bookFingerprintKey: "", fileSha256: fields.fileSha256
            )
            context.insert(created)
            lookup.states[row.id] = created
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
        let didChange = updateLocalRow(id: row.id, kind: kind, fields: fields, protected: protected, lookup: lookup)
        if didChange, kind != .bookmark, let bookId = row.bookId ?? state.serverBookId {
            lookup.changedServerBookIds.insert(bookId)
        }
        return didChange
    }

    /// Creates local rows for live server annotations that have none on this device
    /// and whose book is now here (pulled before the download, or the book was
    /// removed and downloaded again).
    @discardableResult
    func materializePendingAnnotations(
        in context: ModelContext, lookup providedLookup: ShpindexAnnotationBatchLookup? = nil
    ) throws -> Bool {
        let lookup = try providedLookup ?? ShpindexAnnotationBatchLookup(ids: [], in: context)
        let live = FetchDescriptor<ShpindexAnnotationState>(
            predicate: #Predicate { !$0.serverDeleted && !$0.pendingDelete }
        )
        let candidates = try lookup.fetch(live, in: context).filter { $0.serverData != nil && !Self.isDeleting($0) }
        guard !candidates.isEmpty else { return false }
        var highlightIds = FetchDescriptor<Highlight>()
        highlightIds.propertiesToFetch = [\.highlightId]
        var noteIds = FetchDescriptor<AnnotationNote>()
        noteIds.propertiesToFetch = [\.annotationId]
        var bookmarkIds = FetchDescriptor<Bookmark>()
        bookmarkIds.propertiesToFetch = [\.bookmarkId]
        var localIds = Set(try lookup.fetch(highlightIds, in: context).map(\.highlightId))
        localIds.formUnion(try lookup.fetch(noteIds, in: context).map(\.annotationId))
        localIds.formUnion(try lookup.fetch(bookmarkIds, in: context).map(\.bookmarkId))
        let missing = candidates.filter { !localIds.contains($0.annotationId) }
        guard !missing.isEmpty else { return false }
        let books = try lookup.fetch(FetchDescriptor<ShpindexSyncedBook>(), in: context)
        var bookCache: [String: Book?] = [:]
        var changed = false
        for state in missing {
            guard let kind = ShpindexAnnotationKind(rawValue: state.kind),
                  let fields = ShpindexAnnotationFields(payload: state.serverData),
                  let book = try localBook(for: state, books: books, cache: &bookCache, lookup: lookup, in: context),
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
                if let replyTo = fields.replyTo, lookup.replyLinks[state.annotationId] == nil {
                    context.insert(HighlightReplyLink(highlightId: state.annotationId, replyTo: replyTo))
                }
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
            // A newly created highlight/note counts as an update for the inbox (task 0219).
            if kind != .bookmark, let bookId = state.serverBookId {
                lookup.changedServerBookIds.insert(bookId)
            }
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
    /// `unparsed` are ids of live annotation rows the snapshot sent but this client
    /// could not read: they are not "unseen", so their local copies are kept.
    func sweepAnnotationsUnseen(
        in snapshot: Set<UUID>, unparsed: Set<UUID> = [], in context: ModelContext
    ) throws -> Bool {
        let synced = FetchDescriptor<ShpindexAnnotationState>(predicate: #Predicate {
            $0.serverRev > 0 && !$0.serverDeleted && !$0.pendingDelete && $0.dirtyFields == "" && $0.inflightOpId == nil
        })
        let doomed = try context.fetch(synced).filter {
            !snapshot.contains($0.annotationId) && !unparsed.contains($0.annotationId)
        }
        guard !doomed.isEmpty else { return false }
        let lookup = try ShpindexAnnotationBatchLookup(ids: doomed.map(\.annotationId), in: context)
        var changed = false
        for state in doomed {
            changed = deleteLocalRow(id: state.annotationId, lookup: lookup, in: context) || changed
            context.delete(state)
        }
        return changed
    }

    /// `epoch_changed`: old op ids are dropped and their changes re-queued with fresh
    /// ids; rows the restored server lost are pushed again as creates (base_rev 0).
    /// Seen rows with pending edits or deletes are re-queued with base_rev 0 too (§9),
    /// carrying only the changed fields (task 0172).
    func rebaseAnnotationStatesForEpochChange(seen: Set<UUID>, in context: ModelContext) throws {
        let states = try context.fetch(FetchDescriptor<ShpindexAnnotationState>())
        let lookup = try ShpindexAnnotationBatchLookup(
            ids: states.map(\.annotationId).filter { !seen.contains($0) }, in: context
        )
        for state in states {
            if state.inflightOpId != nil {
                let fields = state.inflightFields
                clearInflight(state)
                if fields == Self.deleteMarker {
                    state.pendingDelete = true
                } else if state.dirtyFields != Self.fullCreate {
                    state.dirtyFields = Self.join(Self.split(state.dirtyFields).union(Self.split(fields)))
                }
            }
            guard !seen.contains(state.annotationId) else {
                if state.pendingDelete || !state.dirtyFields.isEmpty {
                    state.dirtyFields = Self.join(Self.split(state.dirtyFields).union([Self.baseRevZeroMarker]))
                }
                continue
            }
            // `serverBookId` and `serverData` stay: they carry the row's sync provenance
            // through the rebase (`hasSyncProvenance`), so a tenant change before the
            // re-create lands still evicts it.
            state.serverRev = 0
            state.serverDeleted = false
            if state.pendingDelete {
                context.delete(state) // Nothing left on the server to delete.
            } else if lookup.localKind(state.annotationId) != nil {
                state.dirtyFields = Self.fullCreate
            } else {
                context.delete(state) // A server row this device never had locally: gone with the restore.
            }
        }
    }

    /// Tenant change (§9): forget sync state for evicted books and for rows the new
    /// tenant does not have, so they are never uploaded into the new tenant, and
    /// delete the local copies of those rows that were synced (task 0172). Rows this
    /// device never pushed keep their local copy. Returns true when a local row went.
    @discardableResult
    func evictAnnotationStates(bookIds: Set<String>, seen: Set<UUID>, in context: ModelContext) throws -> Bool {
        var doomed: [ShpindexAnnotationState] = []
        for state in try context.fetch(FetchDescriptor<ShpindexAnnotationState>()) {
            let evictedBook = state.serverBookId.map { bookIds.contains($0) } ?? false
            let unseenSynced = Self.hasSyncProvenance(state) && !seen.contains(state.annotationId)
            if evictedBook || unseenSynced { doomed.append(state) }
        }
        let synced = doomed.filter(Self.hasSyncProvenance).map(\.annotationId)
        let lookup = ShpindexAnnotationBatchLookup()
        try lookup.loadLocalRows(ids: synced, in: context)
        var changed = false
        for id in synced { changed = lookup.deleteLocal(id, in: context) || changed }
        for state in doomed { context.delete(state) }
        return changed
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

    /// The local row's values, from rows the claim prefetched for its chunk.
    private func localValues(id: UUID, kind: ShpindexAnnotationKind, lookup: ShpindexAnnotationBatchLookup) -> LocalValues? {
        switch kind {
        case .highlight:
            guard let row = lookup.highlights[id] else { return nil }
            let quote = ShpindexAnnotationLocator.highlightText(
                selectedText: row.selectedText, locator: row.locator, anchor: row.anchor
            )
            return LocalValues(
                locator: row.locator, quote: quote, color: row.color, note: row.note, title: nil,
                anchor: row.anchor, createdAt: row.createdAt
            )
        case .note:
            guard let row = lookup.notes[id] else { return nil }
            return LocalValues(
                locator: row.locator, quote: nil, color: nil, note: row.content, title: nil,
                anchor: nil, createdAt: row.createdAt
            )
        case .bookmark:
            guard let row = lookup.bookmarks[id] else { return nil }
            return LocalValues(
                locator: row.locator, quote: nil, color: nil, note: nil, title: row.title,
                anchor: nil, createdAt: row.createdAt
            )
        }
    }

    private func updateLocalRow(
        id: UUID, kind: ShpindexAnnotationKind, fields: ShpindexAnnotationFields,
        protected: Set<String>, lookup: ShpindexAnnotationBatchLookup
    ) -> Bool {
        var changed = false
        // §8: a merged note (two devices' notes joined) may reach 128 KiB and is
        // applied whole. One past that is never cut: the local copy stays.
        var noteApplies = !protected.contains("note")
        if let bytes = fields.oversizedNoteBytes {
            annotationSyncLogger.warning(
                "Annotation \(id.uuidString.lowercased(), privacy: .public): server note is \(bytes, privacy: .public) bytes (limit \(ShpindexAnnotationLocator.maxMergedNoteBytes, privacy: .public)); kept the local note"
            )
            noteApplies = false
        } else if let bytes = fields.largeNoteBytes, noteApplies {
            annotationSyncLogger.warning(
                "Annotation \(id.uuidString.lowercased(), privacy: .public): server note is \(bytes, privacy: .public) bytes, over the \(ShpindexAnnotationLocator.maxNoteBytes, privacy: .public)-byte push limit; applied it"
            )
        }
        switch kind {
        case .highlight:
            guard let row = lookup.highlights[id] else { return false }
            if !protected.contains("color"), let color = fields.color, color != row.color {
                row.color = color
                changed = true
            }
            if noteApplies, fields.hasNote, fields.note != row.note {
                row.note = fields.note
                changed = true
            }
            if changed { row.updatedAt = Date() }
            // Task 0227: a row pulled before this client knew `reply_to` gets it now.
            if let replyTo = fields.replyTo, lookup.replyLinks[id] == nil, let context = row.modelContext {
                context.insert(HighlightReplyLink(highlightId: id, replyTo: replyTo))
                lookup.noteReplyLink(id, replyTo)
                changed = true
            }
        case .note:
            guard let row = lookup.notes[id] else { return false }
            if noteApplies, let note = fields.note, !note.isEmpty, note != row.content {
                row.content = note
                row.updatedAt = Date()
                changed = true
            }
        case .bookmark:
            guard let row = lookup.bookmarks[id] else { return false }
            if !protected.contains("title"), fields.hasTitle, fields.title != row.title {
                row.title = fields.title
                row.updatedAt = Date()
                changed = true
            }
        }
        return changed
    }

    @discardableResult
    private func deleteLocalRow(id: UUID, lookup: ShpindexAnnotationBatchLookup, in context: ModelContext) -> Bool {
        lookup.deleteLocal(id, in: context)
    }

    static func goneOnCreateMessage(kind: String, id: UUID) -> String {
        "Annotation push: the server answered gone to the create of \(kind) \(id.uuidString.lowercased()); deleted it locally"
    }

    /// Reads the imported EPUB's OPF directory and entry paths; nil when the file
    /// cannot be read. Runs before a claim pass, never inside one.
    static func readEPUBContainer(fingerprintKey key: String) async -> ShpindexEPUBContainerInfo? {
        let url = ImportedBookFileURL.resolveExisting(fingerprintKey: key, format: "epub")
        guard let zip = try? ZIPReader(fileURL: url),
              let entry = await zip.entry(forPath: "META-INF/container.xml"),
              let data = try? await zip.extractData(for: entry, maximumBytes: 64 * 1024) else { return nil }
        let paths = await zip.listEntries().lazy.filter { !$0.isDirectory }.map(\.path)
        return ShpindexEPUBContainerInfo(
            opfDirectory: ShpindexAnnotationLocator.opfDirectory(containerXML: data),
            entries: ShpindexEPUBContainerInfo.bounded(paths)
        )
    }

    /// The server has had this row (it was pulled, or a push of it was applied), in this
    /// or an earlier epoch. `serverRev`/`serverDeleted` alone are not enough: an
    /// `epoch_changed` rebase resets them for rows the restored server lost, but keeps
    /// `serverBookId` and `serverData`, which only a pull or an applied push set. A
    /// tenant change must still treat such a row as the old tenant's (task 0172 review).
    static func hasSyncProvenance(_ state: ShpindexAnnotationState) -> Bool {
        state.serverRev > 0 || state.serverDeleted || state.serverBookId != nil || state.serverData != nil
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
        for state: ShpindexAnnotationState, books: [ShpindexSyncedBook], cache: inout [String: Book?],
        lookup: ShpindexAnnotationBatchLookup, in context: ModelContext
    ) throws -> Book? {
        var keys: [String] = []
        if let id = state.serverBookId, let linked = books.first(where: { $0.bookId == id && !$0.purged }),
           let key = linked.fingerprintKey { keys.append(key) }
        if !state.bookFingerprintKey.isEmpty { keys.append(state.bookFingerprintKey) }
        for key in keys {
            if let cached = cache[key] {
                if let book = cached { return book }
                continue
            }
            var descriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.fingerprintKey == key })
            descriptor.fetchLimit = 1
            let book = try lookup.fetch(descriptor, in: context).first
            cache[key] = book
            if let book { return book }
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

    /// Cuts a local note to the wire limit, with a warning: the local copy stays whole.
    private func bounded(_ note: String, id: UUID) -> String {
        let bytes = note.utf8.count
        if bytes > ShpindexAnnotationLocator.maxNoteBytes {
            annotationSyncLogger.warning(
                "Annotation \(id.uuidString.lowercased(), privacy: .public): note is \(bytes, privacy: .public) bytes; pushing the first \(ShpindexAnnotationLocator.maxNoteBytes, privacy: .public)"
            )
        }
        return ShpindexAnnotationLocator.truncated(note, maxBytes: ShpindexAnnotationLocator.maxNoteBytes)
    }

    private static func split(_ value: String) -> Set<String> {
        Set(value.split(separator: ",").map(String.init))
    }

    private static func join(_ values: Set<String>) -> String {
        values.sorted().joined(separator: ",")
    }
}

/// Local annotation rows and sync states for one batch, fetched in a constant number
/// of queries per 400 ids instead of one per row (task 0098). Not `Sendable`: it lives
/// inside one actor method.
final class ShpindexAnnotationBatchLookup {
    static let chunkSize = 400

    var states: [UUID: ShpindexAnnotationState] = [:]
    private(set) var highlights: [UUID: Highlight] = [:]
    private(set) var notes: [UUID: AnnotationNote] = [:]
    private(set) var bookmarks: [UUID: Bookmark] = [:]
    /// Task 0227: `reply_to` of the loaded highlights that have one.
    private(set) var replyLinks: [UUID: AnnotationReplyTo] = [:]
    private var replyLinkRows: [UUID: HighlightReplyLink] = [:]
    /// Server book ids whose live highlights or notes changed locally in this batch (task 0219).
    var changedServerBookIds: Set<String> = []
    /// Fetches issued through this lookup, for tests.
    private(set) var fetches = 0

    /// An empty lookup: fetches through it are counted; rows are loaded on demand.
    init() {}

    init(ids: [UUID], in context: ModelContext) throws {
        try load(ids: ids, states: true, in: context)
    }

    /// Adds the local highlight, note and bookmark rows for `ids` (sync states are not fetched).
    func loadLocalRows(ids: [UUID], in context: ModelContext) throws {
        try load(ids: ids, states: false, in: context)
    }

    private func load(ids: [UUID], states loadStates: Bool, in context: ModelContext) throws {
        for start in stride(from: 0, to: ids.count, by: Self.chunkSize) {
            let chunk = Array(ids[start..<min(start + Self.chunkSize, ids.count)])
            if loadStates {
                for state in try fetch(FetchDescriptor<ShpindexAnnotationState>(
                    predicate: #Predicate { chunk.contains($0.annotationId) }
                ), in: context) { states[state.annotationId] = state }
            }
            for row in try fetch(FetchDescriptor<Highlight>(
                predicate: #Predicate { chunk.contains($0.highlightId) }
            ), in: context) { highlights[row.highlightId] = row }
            for row in try fetch(FetchDescriptor<AnnotationNote>(
                predicate: #Predicate { chunk.contains($0.annotationId) }
            ), in: context) { notes[row.annotationId] = row }
            for row in try fetch(FetchDescriptor<Bookmark>(
                predicate: #Predicate { chunk.contains($0.bookmarkId) }
            ), in: context) { bookmarks[row.bookmarkId] = row }
            for link in try fetch(FetchDescriptor<HighlightReplyLink>(
                predicate: #Predicate { chunk.contains($0.highlightId) }
            ), in: context) {
                replyLinkRows[link.highlightId] = link
                if let value = link.replyTo { replyLinks[link.highlightId] = value }
            }
        }
    }

    func noteReplyLink(_ id: UUID, _ value: AnnotationReplyTo) { replyLinks[id] = value }

    func fetch<T: PersistentModel>(_ descriptor: FetchDescriptor<T>, in context: ModelContext) throws -> [T] {
        fetches += 1
        return try context.fetch(descriptor)
    }

    func localKind(_ id: UUID) -> ShpindexAnnotationKind? {
        if highlights[id] != nil { return .highlight }
        if notes[id] != nil { return .note }
        if bookmarks[id] != nil { return .bookmark }
        return nil
    }

    /// Deletes the local row for `id`, if any. Returns whether one existed.
    func deleteLocal(_ id: UUID, in context: ModelContext) -> Bool {
        if let link = replyLinkRows.removeValue(forKey: id) {
            context.delete(link)
            replyLinks[id] = nil
        }
        if let row = highlights.removeValue(forKey: id) { context.delete(row); return true }
        if let row = notes.removeValue(forKey: id) { context.delete(row); return true }
        if let row = bookmarks.removeValue(forKey: id) { context.delete(row); return true }
        return false
    }
}
