// Purpose: Task 0172 leftovers from #105/#132: claim fetches per batch, not per row;
// §9 epoch_changed re-queues edits and deletes with base_rev 0; tenant_changed
// deletes the synced rows of evicted books; a position push with more than one
// claim's worth of pending ops sends them all in one pass.

import Foundation
import SwiftData
import Testing
@testable import Shpindle

@Suite("Shpindex sync perf and race leftovers (task 0172)")
struct ShpindexSyncPerfRaceTests {

    private let baseURL = URL(string: "https://sync.example.test")!
    private let serverBookId = "6f1c2a8e-0b7d-4f43-9a51-3c0de2b1a777"
    private let sha = String(repeating: "d", count: 64)
    private var fingerprint: DocumentFingerprint {
        DocumentFingerprint(contentSHA256: sha, fileByteCount: 4096, format: .epub)
    }
    private var bookKey: String { fingerprint.canonicalKey }

    // MARK: - Fixtures

    private func makeDevice() async throws -> PersistenceActor {
        let persistence = PersistenceActor(modelContainer: try PersistenceTestHelper.makeContainer())
        _ = try await PersistenceTestHelper.insertBook(persistence: persistence, sha: sha, byteCount: 4096)
        #expect(try await persistence.prepareInkSyncAccount("acct", reset: false))
        let json = """
        {"id":"\(serverBookId)","rev":1,"title":"Linked","authors":[],
         "file":{"sha256":"\(sha)","size":4096,"fingerprint":"\(bookKey)"}}
        """
        let book = try JSONDecoder().decode(ShpindexLibraryBook.self, from: Data(json.utf8))
        try await persistence.linkShpindexLibraryBook(book, fingerprint: fingerprint, accountKey: "acct")
        return persistence
    }

    private func locator(_ n: Int = 0) -> Shpindle.Locator {
        Shpindle.Locator(
            bookFingerprint: fingerprint, href: "OEBPS/ch\(n).xhtml", progression: 0.4, totalProgression: 0.5,
            cfi: nil, page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: "nobody spoke", textContextBefore: nil, textContextAfter: nil
        )
    }

    private func highlightRow(id: UUID, rev: Int64, color: String = "pink") -> ShpindexPulledAnnotation {
        let payload = """
        {"book_id":"\(serverBookId)","kind":"highlight",
         "locator":{"href":"OEBPS/ch09.xhtml","locations":{"progression":0.42},"text":{"highlight":"nobody spoke"}},
         "color":"\(color)","file_sha256":"\(sha)","client_created_at":"2026-12-04T22:40:51Z"}
        """
        return ShpindexPulledAnnotation(
            id: id, rev: rev, deleted: false, bookId: serverBookId, kind: .highlight, payload: Data(payload.utf8)
        )
    }

    private var linkedBook: ShpindexBookRecord {
        ShpindexBookRecord(bookId: serverBookId, fingerprintKey: bookKey, fileSha256: sha, rev: 1, removed: false, purged: false)
    }

    private func batch(
        books: [ShpindexBookRecord], annotations: [ShpindexPulledAnnotation], epoch: String = "ep1", tenant: String = "tenantA"
    ) -> InkPullChangeBatch {
        var batch = InkPullChangeBatch(
            books: books, inkUpserts: [], annotationTombstones: [], cursor: "i:\(epoch):\(tenant):50",
            epoch: epoch, tenantId: tenant, headRev: 50
        )
        batch.annotations = annotations
        return batch
    }

    /// Pulls `rows` as ordinary synced server rows (state at their rev, local rows created).
    private func pullSynced(_ device: PersistenceActor, _ rows: [ShpindexPulledAnnotation]) async throws {
        try await device.applyPrunedSnapshotResync(batch(books: [linkedBook], annotations: rows))
    }

    private func claim(_ device: PersistenceActor) async throws -> [[String: Any]] {
        let records = try await device.claimAnnotationOpsForPush(
            excluding: [], maxCount: 100, maxBytes: 1 << 20, readContainer: { _ in nil }
        )
        return records.compactMap { try? JSONSerialization.jsonObject(with: $0.body) as? [String: Any] }
    }

    // MARK: - Item 1: claim fetches per batch

    @Test("Claiming a push batch fetches a constant number of times, not once per row")
    func claimFetchCountIsConstant() async throws {
        func fetches(pending: Int) async throws -> (records: Int, fetches: Int) {
            let device = try await makeDevice()
            for n in 0..<pending {
                _ = try await device.addHighlight(
                    locator: locator(n), selectedText: "nobody spoke", color: "yellow", note: nil, toBookWithKey: bookKey
                )
            }
            return try await device.countedFetchesClaimingAnnotationOps(maxCount: 500, containerKeys: [bookKey])
        }
        let small = try await fetches(pending: 5)
        let big = try await fetches(pending: 300)
        #expect(small.records == 5)
        #expect(big.records == 300)
        #expect(small.fetches == big.fetches)
        #expect(big.fetches < 10)
    }

    @Test("A claim capped at maxCount prefetches only the rows it can claim")
    func claimFetchCountIsBoundedByTheBatchNotThePendingTotal() async throws {
        let device = try await makeDevice()
        for n in 0..<900 {
            _ = try await device.addHighlight(
                locator: locator(n), selectedText: "nobody spoke", color: "yellow", note: nil, toBookWithKey: bookKey
            )
        }
        let counted = try await device.countedFetchesClaimingAnnotationOps(maxCount: 50, containerKeys: [bookKey])
        #expect(counted.records == 50)
        // Two base fetches (pending states, linked books) plus one chunk of local rows
        // (highlights, notes, bookmarks and, task 0227, reply links).
        #expect(counted.fetches <= 2 + 4)
    }

    // MARK: - Item 2: §9 epoch_changed and tenant_changed

    @Test("epoch_changed re-queues a pending edit on a seen row with base_rev 0 and only the changed field")
    func epochChangedEditUsesBaseRevZero() async throws {
        let device = try await makeDevice()
        let id = UUID()
        try await pullSynced(device, [highlightRow(id: id, rev: 10)])
        try await device.updateHighlightColor(highlightId: id, color: "blue")

        // The restored server still has the row, at a new revision.
        try await device.applyEpochChangedSnapshotResync(batch(books: [linkedBook], annotations: [highlightRow(id: id, rev: 3)], epoch: "ep2"))

        let op = try #require(try await claim(device).first)
        #expect(op["base_rev"] as? Int == 0)
        #expect(op["action"] as? String == "upsert")
        let fields = try #require(op["fields"] as? [String: Any])
        #expect(Set(fields.keys) == ["color"])
        #expect(op["book_id"] == nil)   // an edit, not a create
    }

    @Test("epoch_changed re-queues an in-flight edit and a pending delete with base_rev 0")
    func epochChangedInflightAndDeleteUseBaseRevZero() async throws {
        let device = try await makeDevice()
        let edited = UUID()
        let deleted = UUID()
        try await pullSynced(device, [highlightRow(id: edited, rev: 10), highlightRow(id: deleted, rev: 11)])
        try await device.updateHighlightColor(highlightId: edited, color: "blue")
        _ = try await claim(device)   // the edit is now in flight under the old epoch
        try await device.removeHighlight(highlightId: deleted)

        try await device.applyEpochChangedSnapshotResync(batch(
            books: [linkedBook], annotations: [highlightRow(id: edited, rev: 4), highlightRow(id: deleted, rev: 5)], epoch: "ep2"
        ))

        let ops = try await claim(device)
        #expect(ops.count == 2)
        let edit = try #require(ops.first { $0["id"] as? String == edited.uuidString.lowercased() })
        let delete = try #require(ops.first { $0["id"] as? String == deleted.uuidString.lowercased() })
        #expect(edit["base_rev"] as? Int == 0)
        #expect(Set((edit["fields"] as? [String: Any] ?? [:]).keys) == ["color"])
        #expect(delete["action"] as? String == "delete")
        #expect(delete["base_rev"] as? Int == 0)
    }

    @Test("A later ordinary edit after the epoch re-queue was pushed uses the row's revision again")
    func baseRevZeroIsOneShot() async throws {
        let device = try await makeDevice()
        let id = UUID()
        try await pullSynced(device, [highlightRow(id: id, rev: 10)])
        try await device.updateHighlightColor(highlightId: id, color: "blue")
        try await device.applyEpochChangedSnapshotResync(batch(books: [linkedBook], annotations: [highlightRow(id: id, rev: 3)], epoch: "ep2"))
        let first = try await device.claimAnnotationOpsForPush(excluding: [], maxCount: 10, maxBytes: 1 << 20, readContainer: { _ in nil })
        let op = try #require(first.first)
        try await device.applyAnnotationPushOutcomes([.init(
            opId: op.opId, annotationId: id, status: "applied", rev: 12, bookId: serverBookId, entity: nil
        )])

        try await device.updateHighlightColor(highlightId: id, color: "green")
        let next = try #require(try await claim(device).first)
        #expect(next["base_rev"] as? Int == 12)
    }

    @Test("tenant_changed deletes synced rows of evicted books and synced rows the new tenant lacks; never-synced rows stay")
    func tenantChangedDeletesEvictedSyncedRows() async throws {
        let device = try await makeDevice()
        let synced = UUID()
        try await pullSynced(device, [highlightRow(id: synced, rev: 10)])
        let localOnly = try await device.addHighlight(
            locator: locator(1), selectedText: "never pushed", color: "yellow", note: nil, toBookWithKey: bookKey
        )

        // The new tenant does not have the book: it is evicted.
        try await device.applyTenantChangedSnapshotResync(batch(books: [], annotations: [], tenant: "tenantB"))

        let ids = Set(try await device.fetchHighlights(forBookWithKey: bookKey).map(\.highlightId))
        #expect(!ids.contains(synced))
        #expect(ids.contains(localOnly.highlightId))
    }

    @Test("tenant_changed deletes a synced row the new tenant's snapshot lacks, even on a book it keeps")
    func tenantChangedDeletesUnseenSyncedRows() async throws {
        let device = try await makeDevice()
        let gone = UUID()
        let kept = UUID()
        try await pullSynced(device, [highlightRow(id: gone, rev: 10), highlightRow(id: kept, rev: 11)])

        try await device.applyTenantChangedSnapshotResync(batch(
            books: [linkedBook], annotations: [highlightRow(id: kept, rev: 2)], tenant: "tenantB"
        ))

        let ids = Set(try await device.fetchHighlights(forBookWithKey: bookKey).map(\.highlightId))
        #expect(ids == [kept])
        // An edit to nothing cannot later push the evicted row into the new tenant.
        #expect(try await claim(device).isEmpty)
    }

    // MARK: - Review round 1: sync provenance survives an epoch rebase

    enum TenantRecovery: String, CaseIterable, Sendable { case tenantChanged, tenantAndEpochChanged }

    private func recoverTenant(_ device: PersistenceActor, _ recovery: TenantRecovery, _ batch: InkPullChangeBatch) async throws {
        switch recovery {
        case .tenantChanged: try await device.applyTenantChangedSnapshotResync(batch)
        case .tenantAndEpochChanged: try await device.applyTenantAndEpochChangedSnapshotResync(batch)
        }
    }

    /// A synced highlight the restored server lost is rebased to a create (rev 0) and
    /// claimed, but its push has not succeeded; a never-synced highlight sits beside it.
    private func rebasedAfterEpochChange() async throws -> (PersistenceActor, synced: UUID, localOnly: UUID) {
        let device = try await makeDevice()
        let synced = UUID()
        try await pullSynced(device, [highlightRow(id: synced, rev: 10)])
        let localOnly = try await device.addHighlight(
            locator: locator(1), selectedText: "never pushed", color: "yellow", note: nil, toBookWithKey: bookKey
        )
        try await device.applyEpochChangedSnapshotResync(batch(books: [linkedBook], annotations: [], epoch: "ep2"))
        let ops = try await claim(device)   // the rebuilt creates are in flight
        #expect(ops.contains { $0["id"] as? String == synced.uuidString.lowercased() && $0["base_rev"] as? Int == 0 })
        return (device, synced, localOnly.highlightId)
    }

    @Test("After an epoch rebase, a tenant change still deletes the synced row of an evicted book", arguments: TenantRecovery.allCases)
    func epochRebaseThenTenantEvictsSyncedRowOfEvictedBook(_ recovery: TenantRecovery) async throws {
        let (device, synced, localOnly) = try await rebasedAfterEpochChange()

        try await recoverTenant(device, recovery, batch(books: [], annotations: [], epoch: "ep3", tenant: "tenantB"))

        let ids = Set(try await device.fetchHighlights(forBookWithKey: bookKey).map(\.highlightId))
        #expect(!ids.contains(synced))
        #expect(ids.contains(localOnly))
    }

    @Test("After an epoch rebase, a tenant change still deletes a synced row its snapshot lacks", arguments: TenantRecovery.allCases)
    func epochRebaseThenTenantEvictsUnseenSyncedRow(_ recovery: TenantRecovery) async throws {
        let (device, synced, localOnly) = try await rebasedAfterEpochChange()

        // The new tenant has the book but not the row.
        try await recoverTenant(device, recovery, batch(books: [linkedBook], annotations: [], epoch: "ep3", tenant: "tenantB"))

        let ids = Set(try await device.fetchHighlights(forBookWithKey: bookKey).map(\.highlightId))
        #expect(!ids.contains(synced))
        #expect(ids.contains(localOnly))
        // Only the never-synced row may go to the new tenant, as a create.
        let pushed = try await claim(device).compactMap { $0["id"] as? String }
        #expect(!pushed.contains(synced.uuidString.lowercased()))
    }

    // MARK: - Item 5: more than one claim's worth of pending positions

    @Test("A position push with 600 pending ops sends all of them in one pass")
    func positionPushDrainsMoreThanOneClaim() async throws {
        let container = try PersistenceTestHelper.makeContainer()
        let persistence = PersistenceActor(modelContainer: container)
        let context = ModelContext(container)
        let locator = Data(#"{"href":"c.xhtml","locations":{"progression":0.5}}"#.utf8)
        for n in 0..<600 {
            let state = ShpindexPositionState(bookId: "book-\(n)")
            state.pendingOpId = UUID()
            state.pendingLocatorData = locator
            state.pendingClientTime = Date(timeIntervalSince1970: 1_000 + Double(n))
            context.insert(state)
        }
        try context.save()
        let transport = ApplyingPushTransport()
        let client = ShpindexInkSyncClient(baseURL: baseURL, bearerToken: "tok", transport: transport, store: persistence)

        let summary = try await client.pushPositions()

        #expect(summary.sent == 600)
        #expect(summary.applied == 600)
        #expect(try await persistence.pendingPositionOpCount() == 0)
    }

    @Test("600 pending ops that all answer retry are each sent once in a pass, the last 100 included")
    func positionPushRetriesDoNotHideTheRest() async throws {
        let container = try PersistenceTestHelper.makeContainer()
        let persistence = PersistenceActor(modelContainer: container)
        let context = ModelContext(container)
        let locator = Data(#"{"href":"c.xhtml","locations":{"progression":0.5}}"#.utf8)
        for n in 0..<600 {
            let state = ShpindexPositionState(bookId: "book-\(n)")
            state.pendingOpId = UUID()
            state.pendingLocatorData = locator
            state.pendingClientTime = Date(timeIntervalSince1970: 1_000 + Double(n))
            context.insert(state)
        }
        try context.save()
        let transport = ApplyingPushTransport(status: "retry")
        let client = ShpindexInkSyncClient(baseURL: baseURL, bearerToken: "tok", transport: transport, store: persistence)

        let summary = try await client.pushPositions()

        #expect(summary.sent == 600)
        #expect(await transport.sendsPerOp.values.allSatisfy { $0 == 1 })
        #expect(await transport.sendsPerOp.count == 600)
    }
}

/// Answers every pushed op with `status` and records how often each op id was sent.
private actor ApplyingPushTransport: ShpindexHTTPTransport {
    let status: String
    private(set) var sendsPerOp: [String: Int] = [:]
    init(status: String = "applied") { self.status = status }

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        guard request.url.path == "/v1/sync/push" else {
            throw ShpindexSyncError.httpError(statusCode: 404, message: "unrouted")
        }
        let ops = (try? JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any])?["ops"]
            as? [[String: Any]] ?? []
        for op in ops { if let id = op["op_id"] as? String { sendsPerOp[id, default: 0] += 1 } }
        let results = ops.map { op -> [String: Any] in
            ["op_id": op["op_id"] ?? "", "rev": 42, "status": status, "id": op["book_id"] ?? "", "book_id": op["book_id"] ?? ""]
        }
        let body = try JSONSerialization.data(withJSONObject: ["results": results, "head_rev": 42])
        return ShpindexHTTPResponse(statusCode: 200, body: body)
    }
}
