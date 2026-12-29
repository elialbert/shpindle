// Purpose: Reading-position sync storage for Shpindex (task 92): queue a
// `position/set` op when a linked book's Readium position is saved, apply push
// results, apply pulled `position` rows (adopting them when no local op is
// pending, §16.6), §9 resync handling, and new-device restore selection.
//
// @coordinates-with: ShpindexPositionSync.swift, ShpindexPositionState.swift,
//   PersistenceActor+ReadingPosition.swift, PersistenceActor+InkReconcile.swift

import Foundation
import os
import SwiftData

extension PersistenceActor: ShpindexPositionPersisting {

    // MARK: - Enqueue (called inside saveShpindleLocator's context)

    /// Queues a push for `book`'s new Readium position when the device is signed
    /// in and the book is linked to a Shpindex book. Returns true when an op was
    /// created or updated. The caller saves the context.
    func enqueueShpindexPosition(
        book: Book, envelope: ShpindleLocator, legacy: Locator, in context: ModelContext
    ) throws -> Bool {
        guard envelope.engine == .readium, let json = envelope.readiumLocatorJSON,
              let locator = ShpindexPositionLocator.normalize(
                Data(json.utf8), fallbackTotalProgression: legacy.totalProgression
              ) else { return false }
        return try enqueueShpindexPosition(book: book, locator: locator, in: context)
    }

    /// Queues a push for a PDF book's new page (task 0101). PDF positions use the
    /// same Readium PDF form as PDF annotations: fixed href, 1-based `position`.
    func enqueueShpindexPDFPosition(book: Book, legacy: Locator, in context: ModelContext) throws -> Bool {
        guard book.fingerprint.format == .pdf, let page = legacy.page,
              let locator = ShpindexPositionLocator.pdfLocator(page: page, totalProgression: legacy.totalProgression)
        else { return false }
        return try enqueueShpindexPosition(book: book, locator: locator, in: context)
    }

    func enqueueShpindexPosition(book: Book, locator: Data, in context: ModelContext) throws -> Bool {
        let states = try context.fetch(FetchDescriptor<InkSyncState>())
        guard states.contains(where: { $0.stateKey.hasPrefix("account:") }),
              let linked = try linkedSyncedBook(for: book, in: context) else { return false }

        guard let state = try positionState(bookId: linked.bookId, create: true, in: context) else { return false }
        let openOffer = try positionOffer(bookId: linked.bookId, create: false, in: context).flatMap { $0.isOpen ? $0 : nil }
        if state.pendingOpId == nil, !state.serverDeleted,
           ShpindexPositionLocator.isRedundantUpload(locator, over: state.serverLocatorData) {
            return false
        }
        if state.pendingOpId != nil, !state.pendingSent,
           ShpindexPositionLocator.isRedundantUpload(locator, over: state.pendingLocatorData) {
            return false
        }
        // 0210: an anchored op already in flight must not be followed by an
        // unanchored one for the same place; applied late it would strip the anchor.
        if state.pendingOpId != nil, state.pendingSent,
           ShpindexPositionLocator.contentAnchor(of: state.pendingLocatorData) != nil,
           ShpindexPositionLocator.contentAnchor(of: locator) == nil,
           ShpindexPositionLocator.samePlace(state.pendingLocatorData, locator) {
            return false
        }
        // §16.2: a sent op is never modified; a newer position gets a new op id.
        if state.pendingOpId == nil || state.pendingSent {
            state.pendingOpId = UUID()
            state.pendingSent = false
        }
        state.pendingLocatorData = locator
        state.pendingFileSha256 = linked.fileSha256 ?? book.fingerprint.contentSHA256
        state.pendingClientTime = Date()
        // §16.6: while an offer is open, reading on pushes on the base that lost to
        // it, so the server keeps the offered position (it still records this
        // device's report) until the user answers Go or Stay.
        state.pendingBaseRev = openOffer?.localBaseRev ?? state.serverRev
        return true
    }

    // MARK: - ShpindexPositionPersisting

    func claimPositionOpsForPush() async throws -> [ShpindexPositionPushRecord] {
        let context = ModelContext(modelContainer)
        let states = try context.fetch(FetchDescriptor<ShpindexPositionState>())
        var records: [ShpindexPositionPushRecord] = []
        // Never-sent ops go first. Retries rotate: the least recently tried goes first
        // (ties by client time), so more than 500 persistently failing ops each get a
        // turn and cannot hold back a fresh one, even after its first failed push.
        let pendingIds = Set(states.compactMap(\.pendingOpId))
        positionLastClaimed = positionLastClaimed.filter { pendingIds.contains($0.key) }
        let lastClaimed = positionLastClaimed
        let ordered = states.sorted { a, b in
            if a.pendingSent != b.pendingSent { return !a.pendingSent }
            let ta = a.pendingOpId.flatMap { lastClaimed[$0] } ?? 0
            let tb = b.pendingOpId.flatMap { lastClaimed[$0] } ?? 0
            if ta != tb { return ta < tb }
            return (a.pendingClientTime ?? .distantPast) < (b.pendingClientTime ?? .distantPast)
        }
        for state in ordered {
            guard let opId = state.pendingOpId, let locator = state.pendingLocatorData else { continue }
            records.append(ShpindexPositionPushRecord(
                opId: opId, bookId: state.bookId, baseRev: state.pendingBaseRev,
                locatorData: locator, fileSha256: state.pendingFileSha256,
                clientTime: state.pendingClientTime ?? Date()
            ))
            state.pendingSent = true
            if records.count >= ShpindexPositionClaim.maxOps { break }
        }
        if context.hasChanges { try context.save() }
        return records
    }

    func markPositionOpsAttempted(opIds: [UUID]) async {
        positionClaimSequence += 1
        for id in opIds { positionLastClaimed[id] = positionClaimSequence }
    }

    func applyPositionPushApplied(opId: UUID, bookId: String, rev: Int64) async throws {
        let context = ModelContext(modelContainer)
        guard let state = try positionState(bookId: bookId, create: false, in: context) else { return }
        if state.pendingOpId == opId {
            state.serverLocatorData = state.pendingLocatorData
            state.serverTotalProgression = ShpindexPositionLocator.summary(of: state.pendingLocatorData)?.totalProgression
            state.serverFileSha256 = state.pendingFileSha256
            state.serverClientTime = state.pendingClientTime
            state.serverUpdatedAt = Date()
            state.serverDeviceName = nil
            state.serverDeleted = false
            clearPending(state)
        } else if state.pendingOpId != nil, !state.pendingSent {
            // A newer local op superseded this one; base it on the rev just written.
            state.pendingBaseRev = max(state.pendingBaseRev, rev)
        }
        state.serverRev = max(state.serverRev, rev)
        // This device's position is now newer on the server than any offer.
        if let offer = try positionOffer(bookId: bookId, create: false, in: context), offer.rev < rev {
            offer.answeredRev = max(offer.answeredRev, offer.rev)
        }
        try context.save()
    }

    func applyPositionPushConflict(opId: UUID, bookId: String, server: ShpindexPulledPosition?) async throws {
        let context = ModelContext(modelContainer)
        guard let state = try positionState(bookId: bookId, create: false, in: context) else { return }
        let lostOp = state.pendingOpId == opId
        let localBaseRev = lostOp ? state.pendingBaseRev : nil
        let localLocator = lostOp ? state.pendingLocatorData : nil
        if let server, server.rev >= state.serverRev {
            recordBaseline(server, on: state)
            // Task 0105: the server position is gone, so an open offer has nothing to offer.
            if server.deleted { try closePositionOffer(bookId: bookId, in: context) }
            if !server.deleted {
                try recordPositionOffer(
                    server, state: state, localBaseRev: localBaseRev, localLocator: localLocator, in: context
                )
            }
        }
        // §16.6: keep the local position. The sent op is never re-sent (§16.2);
        // Stay or Go pushes a new one on the offer's rev.
        if lostOp { clearPending(state) }
        try context.save()
    }

    func dropPositionOp(opId: UUID, bookId: String, gone: Bool) async throws {
        let context = ModelContext(modelContainer)
        guard let state = try positionState(bookId: bookId, create: false, in: context) else { return }
        if state.pendingOpId == opId { clearPending(state) }
        if gone {
            state.serverDeleted = true
            try closePositionOffer(bookId: bookId, in: context)
        }
        try context.save()
    }

    func pendingPositionOpCount() async throws -> Int {
        let context = ModelContext(modelContainer)
        return try context.fetch(FetchDescriptor<ShpindexPositionState>())
            .filter { $0.pendingOpId != nil }.count
    }

    func positionRestoreBookIds(now: Date) async throws -> [String]? {
        let context = ModelContext(modelContainer)
        guard try context.fetchCount(FetchDescriptor<Book>()) == 0 else { return nil }
        let books = Dictionary(
            try context.fetch(FetchDescriptor<ShpindexSyncedBook>()).map { ($0.bookId, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let candidates = try context.fetch(FetchDescriptor<ShpindexPositionState>()).map { state in
            let book = books[state.bookId]
            return ShpindexPositionRestore.Candidate(
                bookId: state.bookId,
                positionTime: state.serverClientTime ?? state.serverUpdatedAt,
                totalProgression: state.serverTotalProgression,
                positionDeleted: state.serverDeleted || state.serverLocatorData == nil,
                hasFile: !(book?.fileSha256 ?? "").isEmpty,
                bookRemoved: book == nil || book?.removed == true || book?.purged == true
            )
        }
        return ShpindexPositionRestore.select(candidates, now: now)
    }

    // MARK: - Pull application (called inside the reconcile contexts)

    struct PositionPullOutcome: Sendable {
        var rows = 0, deleted = 0, adopted = 0, offers = 0
        /// Books whose position moved (adopted or offered) and the device that moved it (task 0219).
        var moved: [(bookId: String, deviceName: String?, deviceId: String?)] = []
    }

    /// Applies pulled `position` rows. `snapshot` rows are authoritative and are
    /// applied even when their rev is not newer than the stored baseline.
    @discardableResult
    func applyPulledPositions(
        _ rows: [ShpindexPulledPosition], snapshot: Bool, in context: ModelContext
    ) throws -> PositionPullOutcome {
        var outcome = PositionPullOutcome()
        for row in rows {
            outcome.rows += 1
            guard let state = try positionState(bookId: row.bookId, create: true, in: context) else { continue }
            if !snapshot, state.serverRev > 0, row.rev <= state.serverRev { continue }
            recordBaseline(row, on: state)
            if row.deleted {
                // Task 0105: a deleted server position (tombstone, purge) clears the offer.
                try closePositionOffer(bookId: row.bookId, in: context)
                outcome.deleted += 1
                continue
            }
            let openOffer = try positionOffer(bookId: row.bookId, create: false, in: context)
                .flatMap { $0.isOpen ? $0 : nil }
            if state.pendingOpId != nil || openOffer != nil {
                // §16.6: never overwrite a local position that is still pending or
                // already differs from an unanswered offer; offer this one instead.
                if try recordPositionOffer(
                    row, state: state,
                    localBaseRev: state.pendingOpId != nil ? state.pendingBaseRev : nil,
                    localLocator: state.pendingLocatorData, in: context
                ) {
                    outcome.offers += 1
                    outcome.moved.append((row.bookId, row.deviceName, row.deviceId))
                }
            } else if try adoptServerPosition(state, in: context) {
                outcome.adopted += 1
                outcome.moved.append((row.bookId, row.deviceName, row.deviceId))
            }
        }
        if outcome.rows > 0 {
            positionLogger.notice(
                "Position pull: rows \(outcome.rows, privacy: .public) (deleted \(outcome.deleted, privacy: .public)), adopted \(outcome.adopted, privacy: .public), offers \(outcome.offers, privacy: .public)"
            )
        }
        return outcome
    }

    /// §9 epoch_changed: server revs restart, so rebase every baseline to 0 and
    /// re-issue pending ops with fresh op ids and `base_rev` 0.
    ///
    /// Offers (task 0105): every offer row is deleted, answered or open. Their revs
    /// belong to the old epoch, and new-epoch revs restart low, so a kept
    /// `answeredRev` would suppress real new offers and a kept open offer could
    /// share its rev with an unrelated new one. After the reset the snapshot treats
    /// each book afresh: a book with a pending local op gets a new-epoch offer; a
    /// book without one adopts the server position only when it is newer by time
    /// (as for any pull). An answer to a pre-reset offer still on screen finds no
    /// offer, or one at another place (`answerPositionOffer(shown:)`), and changes
    /// nothing; the reader re-reads the open offer after every answer.
    func rebasePositionStatesForEpochChange(in context: ModelContext) throws {
        for state in try context.fetch(FetchDescriptor<ShpindexPositionState>()) {
            state.serverRev = 0
            state.offerRev = nil
            if state.pendingOpId != nil {
                state.pendingOpId = UUID()
                state.pendingBaseRev = 0
                state.pendingSent = false
            }
        }
        for offer in try context.fetch(FetchDescriptor<ShpindexPositionOffer>()) { context.delete(offer) }
    }

    /// §9 tenant change: drop position state for books of the evicted tenant.
    func evictPositionStates(bookIds: Set<String>, in context: ModelContext) throws {
        guard !bookIds.isEmpty else { return }
        for state in try context.fetch(FetchDescriptor<ShpindexPositionState>())
        where bookIds.contains(state.bookId) {
            context.delete(state)
        }
        for offer in try context.fetch(FetchDescriptor<ShpindexPositionOffer>())
        where bookIds.contains(offer.bookId) {
            context.delete(offer)
        }
    }

    func deleteAllPositionStates(in context: ModelContext) throws {
        for state in try context.fetch(FetchDescriptor<ShpindexPositionState>()) { context.delete(state) }
        for offer in try context.fetch(FetchDescriptor<ShpindexPositionOffer>()) { context.delete(offer) }
    }

    /// After a library download links a book, open it at the synced position when
    /// the device has none of its own yet (task 92 Work 3).
    func adoptStoredPosition(bookId: String, in context: ModelContext) throws {
        guard let state = try positionState(bookId: bookId, create: false, in: context),
              state.pendingOpId == nil, !state.serverDeleted else { return }
        _ = try adoptServerPosition(state, in: context)
    }

    // MARK: - Helpers

    private var positionLogger: TailLogger {
        TailLogger(subsystem: "com.elialbert.shpindle", category: "ShpindexPositionSync")
    }

    func positionState(
        bookId: String, create: Bool, in context: ModelContext
    ) throws -> ShpindexPositionState? {
        let id = bookId
        var descriptor = FetchDescriptor<ShpindexPositionState>(predicate: #Predicate { $0.bookId == id })
        descriptor.fetchLimit = 1
        if let existing = try context.fetch(descriptor).first { return existing }
        guard create else { return nil }
        let state = ShpindexPositionState(bookId: bookId)
        context.insert(state)
        return state
    }

    func linkedSyncedBook(for book: Book, in context: ModelContext) throws -> ShpindexSyncedBook? {
        let key = book.fingerprintKey
        let byKey = FetchDescriptor<ShpindexSyncedBook>(predicate: #Predicate { $0.fingerprintKey == key })
        if let match = try context.fetch(byKey).first(where: { !$0.purged }) { return match }
        let sha = book.fingerprint.contentSHA256
        guard !sha.isEmpty else { return nil }
        let bySha = FetchDescriptor<ShpindexSyncedBook>(predicate: #Predicate { $0.fileSha256 == sha })
        return try context.fetch(bySha).first(where: { !$0.purged })
    }

    private func recordBaseline(_ row: ShpindexPulledPosition, on state: ShpindexPositionState) {
        state.serverRev = row.rev
        state.serverDeleted = row.deleted
        state.serverLocatorData = row.deleted ? nil : row.locatorData
        state.serverTotalProgression = row.deleted ? nil : row.totalProgression
        state.serverFileSha256 = row.fileSha256
        state.serverClientTime = row.clientTime
        state.serverUpdatedAt = row.updatedAt
        state.serverDeviceName = row.deviceName
    }

    func clearPending(_ state: ShpindexPositionState) {
        state.pendingOpId = nil
        state.pendingLocatorData = nil
        state.pendingFileSha256 = nil
        state.pendingClientTime = nil
        state.pendingBaseRev = 0
        state.pendingSent = false
    }

    /// Writes the server baseline into the local book's `ReadingPosition` when the
    /// book is local, the file matches, and the local position is absent or older.
    /// The open reader is not moved; the position applies on the next open.
    private func adoptServerPosition(_ state: ShpindexPositionState, in context: ModelContext) throws -> Bool {
        guard !state.serverDeleted, let data = state.serverLocatorData,
              let book = try localBook(bookId: state.bookId, in: context) else { return false }
        if let serverSha = state.serverFileSha256, !serverSha.isEmpty,
           serverSha.lowercased() != book.fingerprint.contentSHA256.lowercased() {
            return false
        }
        let serverTime = state.serverClientTime ?? state.serverUpdatedAt ?? .distantPast
        if let local = book.readingPosition, local.updatedAt >= serverTime { return false }
        let written = try writeLocalPosition(
            book: book, locatorData: data, updatedAt: serverTime,
            deviceId: "shpindex:" + (state.serverDeviceName ?? "server"), in: context
        )
        // Task 0127: the next open lands here, not where this device left off.
        // Release names only the opaque book id and revision; where in the
        // book, and from which device, stay private outside DEBUG.
        if written, let place = ShpindexPositionLocator.summary(of: data) {
            #if DEBUG
            positionLogger.notice(
                "Position adopted for \(state.bookId, privacy: .public) rev \(state.serverRev, privacy: .public) from \(state.serverDeviceName ?? "server", privacy: .public): \(place.href, privacy: .public) p=\(place.progression ?? -1, privacy: .public) total=\(place.totalProgression ?? -1, privacy: .public)")
            #else
            positionLogger.notice(
                "Position adopted for \(state.bookId, privacy: .public) rev \(state.serverRev, privacy: .public) from \(state.serverDeviceName ?? "server", privacy: .private): \(place.href, privacy: .private) p=\(place.progression ?? -1, privacy: .private)")
            #endif
        }
        return written
    }
}
