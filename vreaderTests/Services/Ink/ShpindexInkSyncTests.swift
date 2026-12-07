// Purpose: Unit tests for SwiftData SchemaV12 persistence and `ShpindexInkSyncClient`
// push/pull/conflict/gone/tombstone round-trips, teammate `team_annotation` ink,
// `team_member` privacy eviction, atomic teammate snapshot replacement (`410` on
// `/v1/team/changes`), and tenant/epoch reconciliation (`tenant_changed`,
// `tenant_and_epoch_changed`, push-triggered `epoch_changed` with changed `tenant_id`)
// (task 0023 §4, sync-protocol.md §5–§9).

import Foundation
import SwiftData
import Testing
@testable import vreader

/// Thread-safe scripted HTTP transport stub for deterministic sync tests.
private actor ScriptedShpindexTransport: ShpindexHTTPTransport {
    private var handlers: [(ShpindexHTTPRequest) throws -> ShpindexHTTPResponse] = []
    private(set) var recordedRequests: [ShpindexHTTPRequest] = []

    func enqueue(_ handler: @escaping @Sendable (ShpindexHTTPRequest) throws -> ShpindexHTTPResponse) {
        handlers.append(handler)
    }

    func enqueueJSON(statusCode: Int = 200, json: String) {
        handlers.append { _ in
            ShpindexHTTPResponse(statusCode: statusCode, body: Data(json.utf8))
        }
    }

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        recordedRequests.append(request)
        guard !handlers.isEmpty else {
            throw ShpindexSyncError.httpError(statusCode: 500, message: "No scripted response for \(request.method) \(request.url.path)")
        }
        let next = handlers.removeFirst()
        return try next(request)
    }
}

@Suite("Shpindex ink sync, SwiftData V12, privacy eviction & tenant reconciliation (task 0023)")
struct ShpindexInkSyncTests {

    private let baseURL = URL(string: "https://sync.example.test")!

    private func makePersistence() throws -> PersistenceActor {
        let container = try ModelContainer(
            for: Schema(SchemaV12.models),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        return PersistenceActor(modelContainer: container)
    }

    private func sampleInkRecord(
        id: UUID = UUID(),
        bookId: String = "book-uuid-1",
        fingerprintKey: String = "epub:sha111:1024",
        fileSha256: String? = "sha111",
        color: String = "yellow",
        strokes: [[Int]] = [[1200, 3400, 2400, 3420]],
        rev: Int64 = 0
    ) throws -> InkAnnotationRecord {
        let locator = try InkAnchorBuilder.makeAnchor(
            href: "OEBPS/ch01.xhtml",
            progression: 0.42,
            totalProgression: 0.51,
            position: 12
        )
        let parsedStrokes = try strokes.map { try InkStroke(flatCoordinates: $0) }
        let layout = try InkLayout(aspectRatio: 0.65, fontSize: 18.0)
        return InkAnnotationRecord(
            id: id,
            bookId: bookId,
            bookFingerprintKey: fingerprintKey,
            fileSha256: fileSha256,
            locator: locator,
            color: color,
            opacity: 0.35,
            width: 0.03,
            strokes: parsedStrokes,
            layout: layout,
            clientData: nil,
            rev: rev,
            deleted: false,
            clientCreatedAt: Date(timeIntervalSince1970: 1_765_044_600),
            createdAt: Date(timeIntervalSince1970: 1_765_044_600),
            updatedAt: Date(timeIntervalSince1970: 1_765_044_600)
        )
    }

    // MARK: - Schema V11 -> V12 Migration

    @Test("Disk-backed SchemaV11 store upgrades cleanly to SchemaV12 and persists ink")
    func schemaV11ToV12Migration() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("v12-ink-mig-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("default.store")

        // Seed a V11 store on disk.
        do {
            let v11 = try ModelContainer(for: Schema(SchemaV11.models), configurations: [ModelConfiguration(url: url)])
            let ctx = ModelContext(v11)
            let fp = DocumentFingerprint(contentSHA256: String(repeating: "a", count: 64), fileByteCount: 512, format: .epub)
            ctx.insert(Book(fingerprint: fp, title: "V11 Book", provenance: ImportProvenance(source: .filesApp, importedAt: Date(), originalURLBookmarkData: nil)))
            try ctx.save()
        }

        // Reopen under SchemaV12 with VReaderMigrationPlan.
        let v12 = try ModelContainerFactory.makeContainer(schema: Schema(SchemaV12.models), configuration: ModelConfiguration(url: url))
        let persistence = PersistenceActor(modelContainer: v12)
        let ink = try sampleInkRecord()
        _ = try await persistence.saveLocalInkUpsert(ink)
        let loaded = try await persistence.fetchInkAnnotation(id: ink.id)
        #expect(loaded?.id == ink.id)
        #expect(loaded?.strokes == ink.strokes)
    }

    // MARK: - Push / Pull / Conflict / Gone / Tombstone Round-Trip

    @Test("Push upsert + delete, whole-record conflict adoption, gone deletion, and pull round-trip", .disabled(if: isFastPlanPreiOS27, "SwiftData InkAnnotation.deleted collides with NSManagedObject.isDeleted on iOS < 27"))
    func pushPullConflictGoneAndTombstoneRoundTrip() async throws {
        let persistence = try makePersistence()
        let transport = ScriptedShpindexTransport()
        let client = ShpindexInkSyncClient(baseURL: baseURL, bearerToken: "tok", transport: transport, store: persistence)

        let idApplied = UUID()
        let idConflict = UUID()
        let idGone = UUID()
        let idPulled = UUID()

        // Initial pull seeds epoch, tenant_id, cursor, a synced book, and one server ink record.
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"book","id":"book-uuid-1","rev":10,"deleted":false,
             "data":{"removed":false,"file":{"sha256":"sha111","fingerprint":"epub:sha111:1024"}}},
            {"type":"annotation","id":"\(idPulled.uuidString.lowercased())","rev":11,"deleted":false,
             "data":{"book_id":"book-uuid-1","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.25,"totalProgression":0.25,"position":4}},
                     "color":"blue","strokes":[[100,200,300,400]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                     "file_sha256":"sha111","client_created_at":"2026-12-06T18:10:00Z","created_at":"2026-12-06T18:10:01Z","updated_at":"2026-12-06T18:10:01Z"}}
          ],
          "cursor":"i:ep1:tenantA:11",
          "epoch":"ep1",
          "tenant_id":"tenantA",
          "has_more":false,
          "head_rev":11
        }
        """)

        let pullSummary = try await client.pullChanges()
        #expect(pullSummary.inkUpsertsApplied == 1)
        let state = try await persistence.fetchInkSyncState()
        #expect(state.syncEpoch == "ep1")
        #expect(state.tenantId == "tenantA")
        #expect(state.syncCursor == "i:ep1:tenantA:11")
        #expect((try await persistence.fetchInkAnnotation(id: idPulled))?.color == "blue")

        // Create 3 local ink ops: one will be applied, one will conflict (whole-record), one will return gone.
        let opApplied = try await persistence.saveLocalInkUpsert(try sampleInkRecord(id: idApplied, color: "yellow"))
        let opConflict = try await persistence.saveLocalInkUpsert(try sampleInkRecord(id: idConflict, color: "green", rev: 11))
        let opGone = try await persistence.saveLocalInkUpsert(try sampleInkRecord(id: idGone, color: "pink", rev: 11))

        await transport.enqueueJSON(json: """
        {
          "results": [
            {"op_id":"\(opApplied.opId.uuidString.lowercased())","status":"applied","rev":20,"id":"\(idApplied.uuidString.lowercased())","book_id":"book-uuid-1"},
            {"op_id":"\(opConflict.opId.uuidString.lowercased())","status":"conflict","rev":19,
             "conflicts":[{"field":"color","server":"purple","yours":"green"}],
             "entity":{"type":"annotation","id":"\(idConflict.uuidString.lowercased())","rev":19,"deleted":false,
                       "data":{"book_id":"book-uuid-1","kind":"ink",
                               "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.42,"position":12}},
                               "color":"purple","strokes":[[900,900,1900,1900]],"opacity":0.4,"width":0.04,
                               "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                               "file_sha256":"sha111"}}},
            {"op_id":"\(opGone.opId.uuidString.lowercased())","status":"gone"}
          ],
          "head_rev":20
        }
        """)

        let pushSummary = try await client.pushOutbox()
        #expect(pushSummary.appliedCount == 1)
        #expect(pushSummary.conflictAdoptedCount == 1)
        #expect(pushSummary.goneDeletedCount == 1)
        #expect((try await persistence.fetchPendingInkOutboxOps()).isEmpty)

        // Verify pushed request carried stored epoch and wire fields.
        let pushReq = try #require(await transport.recordedRequests.last)
        let pushBody = try #require(pushReq.body)
        let reqObj = try #require(JSONSerialization.jsonObject(with: pushBody) as? [String: Any])
        #expect(reqObj["epoch"] as? String == "ep1")

        // Verify applied updated rev.
        #expect((try await persistence.fetchInkAnnotation(id: idApplied))?.rev == 20)
        // Verify whole-record conflict adopted server entity (color, strokes, opacity, width, rev).
        let adopted = try #require(try await persistence.fetchInkAnnotation(id: idConflict))
        #expect(adopted.color == "purple")
        #expect(adopted.opacity == 0.4)
        #expect(adopted.width == 0.04)
        #expect(adopted.strokes == [try InkStroke(flatCoordinates: [900, 900, 1900, 1900])])
        #expect(adopted.rev == 19)
        // Verify gone deleted local row.
        #expect(try await persistence.fetchInkAnnotation(id: idGone) == nil)

        // Pull tombstone for `idPulled` → marks local row deleted (excluded from live fetch).
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"annotation","id":"\(idPulled.uuidString.lowercased())","rev":25,"deleted":true,"data":{"book_id":"book-uuid-1"}}
          ],
          "cursor":"i:ep1:tenantA:25",
          "epoch":"ep1",
          "tenant_id":"tenantA",
          "has_more":false,
          "head_rev":25
        }
        """)
        let tombPull = try await client.pullChanges()
        #expect(tombPull.tombstonesApplied == 1)
        #expect((try await persistence.fetchInkAnnotation(id: idPulled))?.deleted == true)
        let liveIds = Set((try await persistence.fetchLiveInkAnnotations(bookFingerprintKey: "epub:sha111:1024")).map(\.id))
        #expect(!liveIds.contains(idPulled))
        #expect(liveIds.contains(idApplied))
    }

    // MARK: - Teammate Feed, UUID Isolation, Privacy Eviction & Snapshot Replacement

    @Test("Teammate ink keys by (userId, id), evicts on team_member tombstone, and atomically replaces on 410")
    func teammateInkIsolationPrivacyEvictionAndSnapshotReplacement() async throws {
        let persistence = try makePersistence()
        let transport = ScriptedShpindexTransport()
        let client = ShpindexInkSyncClient(baseURL: baseURL, bearerToken: "tok", transport: transport, store: persistence)

        // Shared UUID across two teammates and the caller — MUST never collide!
        let sharedId = UUID()
        let aliceOtherId = UUID()
        let bobFreshId = UUID()
        _ = try await persistence.saveLocalInkUpsert(try sampleInkRecord(id: sharedId, color: "yellow"))

        // Initial teammate pull delivers sharedId for BOTH alice and bob, plus aliceOtherId.
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"team_annotation","id":"\(sharedId.uuidString.lowercased())","user_id":"alice","rev":100,"deleted":false,
             "data":{"book_id":"book-uuid-1","user_id":"alice","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.1}},
                     "color":"pink","strokes":[[100,100,200,200]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                     "file_sha256":"sha111"}},
            {"type":"team_annotation","id":"\(aliceOtherId.uuidString.lowercased())","user_id":"alice","rev":101,"deleted":false,
             "data":{"book_id":"book-uuid-1","user_id":"alice","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.2}},
                     "color":"green","strokes":[[300,300,400,400]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                     "file_sha256":"sha111"}},
            {"type":"team_annotation","id":"\(sharedId.uuidString.lowercased())","user_id":"bob","rev":102,"deleted":false,
             "data":{"book_id":"book-uuid-1","user_id":"bob","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.3}},
                     "color":"blue","strokes":[[500,500,600,600]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                     "file_sha256":"sha111"}}
          ],
          "cursor":"ti:ep1:tenantA:1:102",
          "has_more":false,
          "head_rev":102
        }
        """)

        _ = try await client.pullTeamChanges()
        let initialTeam = try await persistence.fetchAllTeammateInkAnnotations()
        #expect(initialTeam.count == 3)
        #expect((try await persistence.fetchInkAnnotation(id: sharedId))?.color == "yellow") // caller untouched

        // Privacy eviction (§7.4): alice disables share_with_team → team_member deleted: true (no per-annotation tombstones).
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"team_member","id":"alice","user_id":"alice","rev":110,"deleted":true,"data":{"user_id":"alice"}}
          ],
          "cursor":"ti:ep1:tenantA:1:110",
          "has_more":false,
          "head_rev":110
        }
        """)
        _ = try await client.pullTeamChanges()
        let afterEvict = try await persistence.fetchAllTeammateInkAnnotations()
        #expect(afterEvict.count == 1)
        #expect(afterEvict[0].userId == "bob")
        #expect(afterEvict[0].annotationId == sharedId)

        // 410 cursor_expired on /v1/team/changes → stages multi-page ts: snapshot and atomically replaces cache,
        // dropping bob's unseen `sharedId` and retaining only `bobFreshId` (after applying a continuation tombstone).
        let carolDeletedMidSnapshot = UUID()
        await transport.enqueueJSON(statusCode: 410, json: #"{"error":"cursor_expired","reason":"team_changed"}"#)
        // Page 1 (no cursor → ts: cursor, has_more: true)
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"team_annotation","id":"\(bobFreshId.uuidString.lowercased())","user_id":"bob","rev":120,"deleted":false,
             "data":{"book_id":"book-uuid-1","user_id":"bob","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.4}},
                     "color":"orange","strokes":[[700,700,800,800]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"}}},
            {"type":"team_annotation","id":"\(carolDeletedMidSnapshot.uuidString.lowercased())","user_id":"carol","rev":121,"deleted":false,
             "data":{"book_id":"book-uuid-1","user_id":"carol","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.5}},
                     "color":"purple","strokes":[[100,200]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"}}}
          ],
          "cursor":"ts:ep1:tenantA:2:125:121",
          "has_more":true,
          "head_rev":125
        }
        """)
        // Page 2 (ts: continuation → deletes carol's row, has_more: false → ti: cursor)
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"team_annotation","id":"\(carolDeletedMidSnapshot.uuidString.lowercased())","user_id":"carol","rev":126,"deleted":true,
             "data":{"book_id":"book-uuid-1","user_id":"carol"}}
          ],
          "cursor":"ti:ep1:tenantA:2:126",
          "has_more":false,
          "head_rev":126
        }
        """)

        let snapSummary = try await client.pullTeamChanges()
        #expect(snapSummary.performedSnapshotReplacement)
        #expect(snapSummary.pagesFetched == 2)

        let replaced = try await persistence.fetchAllTeammateInkAnnotations()
        #expect(replaced.count == 1)
        #expect(replaced[0].userId == "bob")
        #expect(replaced[0].annotationId == bobFreshId)
        #expect((try await persistence.fetchInkSyncState()).teamCursor == "ti:ep1:tenantA:2:126")
    }

    // MARK: - Tenant Change Reconciliation (§7.2, §9)

    @Test("tenant_changed evicts old-tenant synced ink & pending ops on evicted books while retaining local-only ink")
    func tenantChangedReconciliation() async throws {
        let persistence = try makePersistence()
        let transport = ScriptedShpindexTransport()
        let client = ShpindexInkSyncClient(baseURL: baseURL, bearerToken: "tok", transport: transport, store: persistence)

        let oldSyncedInkId = UUID()
        let oldBookPendingInkId = UUID()
        let localOnlyInkId = UUID()
        let oldTeammateInkId = UUID()

        // Seed initial state in tenantA: old-book synced, one synced ink, one teammate ink.
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"book","id":"old-book","rev":10,"deleted":false,
             "data":{"removed":false,"file":{"sha256":"sha-old","fingerprint":"epub:sha-old:100"}}},
            {"type":"annotation","id":"\(oldSyncedInkId.uuidString.lowercased())","rev":11,"deleted":false,
             "data":{"book_id":"old-book","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.2}},
                     "color":"yellow","strokes":[[100,100,200,200]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                     "file_sha256":"sha-old"}}
          ],
          "cursor":"i:ep1:tenantA:11","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":11
        }
        """)
        _ = try await client.pullChanges()

        // Cache an old teammate ink row.
        try await persistence.replaceTeammateInkSnapshot(records: [
            TeammateInkAnnotationRecord(
                userId: "old-teammate", annotationId: oldTeammateInkId, bookId: "old-book",
                bookFingerprintKey: "epub:sha-old:100", fileSha256: "sha-old",
                locator: try InkAnchorBuilder.makeAnchor(href: "OEBPS/ch01.xhtml", progression: 0.2),
                color: "pink", opacity: 0.35, width: 0.03,
                strokes: [try InkStroke(flatCoordinates: [10, 10])],
                layout: try InkLayout(aspectRatio: 0.65, fontSize: 18),
                rev: 12, clientCreatedAt: nil, createdAt: nil, updatedAt: nil
            )
        ], cursor: "ti:ep1:tenantA:1:12", headRev: 12)

        // Add two local unsynced ink records:
        // 1) on evicted old-tenant book (`old-book` / `sha-old`) → MUST be evicted along with its pending outbox op!
        _ = try await persistence.saveLocalInkUpsert(try sampleInkRecord(
            id: oldBookPendingInkId, bookId: "old-book", fingerprintKey: "epub:sha-old:100", fileSha256: "sha-old", rev: 0
        ))
        // 2) on a never-synced local-only book (`local-book` / `sha-local`) → MUST be retained with its outbox op!
        let localOnlyOp = try await persistence.saveLocalInkUpsert(try sampleInkRecord(
            id: localOnlyInkId, bookId: "local-book", fingerprintKey: "epub:sha-local:200", fileSha256: "sha-local", rev: 0
        ))

        // Next pull returns 410 tenant_changed → client pulls empty solo-tenantB snapshot + empty team snapshot.
        await transport.enqueueJSON(statusCode: 410, json: #"{"error":"cursor_expired","reason":"tenant_changed"}"#)
        await transport.enqueueJSON(json: """
        {
          "changes": [],
          "cursor":"i:ep1:tenantB:30","epoch":"ep1","tenant_id":"tenantB","has_more":false,"head_rev":30
        }
        """)
        await transport.enqueueJSON(json: """
        {
          "changes": [],
          "cursor":"ti:ep1:tenantB:1:30","has_more":false,"head_rev":30
        }
        """)

        let res = try await client.pullChanges()
        #expect(res.recoveryReason == .tenantChanged)

        // Old synced ink & old-book pending ink evicted; local-only ink retained.
        #expect(try await persistence.fetchInkAnnotation(id: oldSyncedInkId) == nil)
        #expect(try await persistence.fetchInkAnnotation(id: oldBookPendingInkId) == nil)
        #expect(try await persistence.fetchInkAnnotation(id: localOnlyInkId) != nil)

        // Pending outbox ops targeting evicted old-tenant book removed; local-only op preserved.
        let remainingOps = try await persistence.fetchPendingInkOutboxOps()
        #expect(remainingOps.count == 1)
        #expect(remainingOps[0].opId == localOnlyOp.opId)
        #expect(remainingOps[0].annotationId == localOnlyInkId)

        // Old-team teammate ink cache replaced (now empty) & cursor/tenant_id updated.
        #expect((try await persistence.fetchAllTeammateInkAnnotations()).isEmpty)
        let newState = try await persistence.fetchInkSyncState()
        #expect(newState.tenantId == "tenantB")
        #expect(newState.syncCursor == "i:ep1:tenantB:30")
    }

    // MARK: - Combined Tenant & Epoch Change (Including Push-Triggered `epoch_changed`)

    @Test("Push-triggered epoch_changed with changed snapshot tenant_id runs combined tenant_and_epoch_changed recovery")
    func pushTriggeredEpochChangedWithTenantSwitchReconcilesAndRebuildsOutbox() async throws {
        let persistence = try makePersistence()
        let transport = ScriptedShpindexTransport()
        let client = ShpindexInkSyncClient(baseURL: baseURL, bearerToken: "tok", transport: transport, store: persistence)

        let oldSyncedInkId = UUID()
        let localOnlyInkId = UUID()

        // Seed tenantA epoch ep1.
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"book","id":"old-book","rev":10,"deleted":false,
             "data":{"removed":false,"file":{"sha256":"sha-old","fingerprint":"epub:sha-old:100"}}},
            {"type":"annotation","id":"\(oldSyncedInkId.uuidString.lowercased())","rev":11,"deleted":false,
             "data":{"book_id":"old-book","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.2}},
                     "color":"yellow","strokes":[[100,100,200,200]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                     "file_sha256":"sha-old"}}
          ],
          "cursor":"i:ep1:tenantA:11","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":11
        }
        """)
        _ = try await client.pullChanges()

        // Seed old-team teammate ink.
        try await persistence.replaceTeammateInkSnapshot(records: [
            TeammateInkAnnotationRecord(
                userId: "former-mate", annotationId: UUID(), bookId: "old-book",
                bookFingerprintKey: "epub:sha-old:100", fileSha256: "sha-old",
                locator: try InkAnchorBuilder.makeAnchor(href: "OEBPS/ch01.xhtml", progression: 0.2),
                color: "blue", opacity: 0.35, width: 0.03,
                strokes: [try InkStroke(flatCoordinates: [50, 50])],
                layout: try InkLayout(aspectRatio: 0.65, fontSize: 18),
                rev: 12, clientCreatedAt: nil, createdAt: nil, updatedAt: nil
            )
        ], cursor: "ti:ep1:tenantA:1:12", headRev: 12)

        // Queue one edit on the old-tenant book AND one never-synced local-only ink op.
        _ = try await persistence.saveLocalInkUpsert(try sampleInkRecord(
            id: oldSyncedInkId, bookId: "old-book", fingerprintKey: "epub:sha-old:100", fileSha256: "sha-old", color: "green", rev: 11
        ))
        let originalLocalOp = try await persistence.saveLocalInkUpsert(try sampleInkRecord(
            id: localOnlyInkId, bookId: "local-book", fingerprintKey: "epub:sha-local:200", fileSha256: "sha-local", color: "orange", rev: 0
        ))

        // 1) POST /v1/sync/push returns 410 epoch_changed.
        await transport.enqueueJSON(statusCode: 410, json: #"{"error":"cursor_expired","reason":"epoch_changed"}"#)
        // 2) Full own snapshot pull returns NEW epoch ep2 AND NEW tenant_id tenantB!
        await transport.enqueueJSON(json: """
        {
          "changes": [],
          "cursor":"i:ep2:tenantB:5","epoch":"ep2","tenant_id":"tenantB","has_more":false,"head_rev":5
        }
        """)
        // 3) Full teammate snapshot pull returns empty team feed for tenantB.
        await transport.enqueueJSON(json: """
        {
          "changes": [],
          "cursor":"ti:ep2:tenantB:1:5","has_more":false,"head_rev":5
        }
        """)
        // 4) Retry push of rebuilt outbox: inspect request dynamically to verify ONLY localOnlyInkId
        //    is pushed with a FRESH op_id, base_rev == 0, and epoch == "ep2"!
        await transport.enqueue { request in
            let body = request.body ?? Data()
            let json = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
            let ops = (json["ops"] as? [[String: Any]]) ?? []
            let firstOpId = ops.first?["op_id"] as? String ?? ""
            let resp = """
            {"results":[{"op_id":"\(firstOpId)","status":"applied","rev":6,"id":"\(localOnlyInkId.uuidString.lowercased())","book_id":"new-book-uuid"}],"head_rev":6}
            """
            return ShpindexHTTPResponse(statusCode: 200, body: Data(resp.utf8))
        }

        let pushResult = try await client.pushOutbox()
        #expect(pushResult.triggeredEpochRecovery)
        #expect(pushResult.triggeredTenantAndEpochRecovery)
        #expect(pushResult.appliedCount == 1)

        // Inspect the rebuilt retry push request!
        let retryReq = try #require(await transport.recordedRequests.last)
        let retryBody = try #require(retryReq.body)
        let retryJSON = try #require(JSONSerialization.jsonObject(with: retryBody) as? [String: Any])
        #expect(retryJSON["epoch"] as? String == "ep2")
        let pushedOps = try #require(retryJSON["ops"] as? [[String: Any]])
        // Old-tenant book's op MUST NOT be uploaded into tenantB!
        #expect(pushedOps.count == 1)
        #expect(pushedOps[0]["id"] as? String == localOnlyInkId.uuidString.lowercased())
        #expect(pushedOps[0]["op_id"] as? String != originalLocalOp.opId.uuidString.lowercased()) // fresh op_id!
        #expect((pushedOps[0]["base_rev"] as? Int) == 0)

        // Old-tenant ink & former teammate ink are completely evicted; local-only ink survived and synced!
        #expect(try await persistence.fetchInkAnnotation(id: oldSyncedInkId) == nil)
        #expect((try await persistence.fetchInkAnnotation(id: localOnlyInkId))?.rev == 6)
        #expect((try await persistence.fetchAllTeammateInkAnnotations()).isEmpty)
        let state = try await persistence.fetchInkSyncState()
        #expect(state.syncEpoch == "ep2")
        #expect(state.tenantId == "tenantB")
    }

    @Test("Direct pull 410 tenant_and_epoch_changed reconciles and rebuilds outbox with fresh op_id and base_rev 0")
    func directPullTenantAndEpochChangedReconciliation() async throws {
        let persistence = try makePersistence()
        let transport = ScriptedShpindexTransport()
        let client = ShpindexInkSyncClient(baseURL: baseURL, bearerToken: "tok", transport: transport, store: persistence)

        let oldInkId = UUID()
        let localOnlyId = UUID()

        // Seed tenantA.
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"book","id":"old-book","rev":10,"deleted":false,
             "data":{"removed":false,"file":{"sha256":"sha-old","fingerprint":"epub:sha-old:100"}}},
            {"type":"annotation","id":"\(oldInkId.uuidString.lowercased())","rev":11,"deleted":false,
             "data":{"book_id":"old-book","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.2}},
                     "color":"yellow","strokes":[[100,100]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                     "file_sha256":"sha-old"}}
          ],
          "cursor":"i:ep1:tenantA:11","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":11
        }
        """)
        _ = try await client.pullChanges()

        let origLocalOp = try await persistence.saveLocalInkUpsert(try sampleInkRecord(
            id: localOnlyId, bookId: "local-book", fingerprintKey: "epub:sha-local:200", fileSha256: "sha-local", rev: 0
        ))

        // Pull returns 410 tenant_and_epoch_changed directly.
        await transport.enqueueJSON(statusCode: 410, json: #"{"error":"cursor_expired","reason":"tenant_and_epoch_changed"}"#)
        await transport.enqueueJSON(json: """
        {
          "changes": [],
          "cursor":"i:ep9:tenantC:1","epoch":"ep9","tenant_id":"tenantC","has_more":false,"head_rev":1
        }
        """)
        await transport.enqueueJSON(json: """
        {
          "changes": [],
          "cursor":"ti:ep9:tenantC:1:1","has_more":false,"head_rev":1
        }
        """)

        let summary = try await client.pullChanges()
        #expect(summary.recoveryReason == .tenantAndEpochChanged)
        #expect(try await persistence.fetchInkAnnotation(id: oldInkId) == nil)
        #expect(try await persistence.fetchInkAnnotation(id: localOnlyId) != nil)

        let rebuilt = try await persistence.fetchPendingInkOutboxOps()
        #expect(rebuilt.count == 1)
        #expect(rebuilt[0].annotationId == localOnlyId)
        #expect(rebuilt[0].opId != origLocalOp.opId)
        #expect(rebuilt[0].baseRev == 0)
    }

    // MARK: - Review Finding Regressions (#4, #5, #6, #8)

    @Test("Finding #4 & P2: combined tenant_and_epoch_changed preserves pending local changes, rebases rev to new epoch, and supports subsequent push, edit, and pull", .disabled(if: isFastPlanPreiOS27, "SwiftData InkAnnotation.deleted collides with NSManagedObject.isDeleted on iOS < 27"))
    func combinedTenantAndEpochRecoveryPreservesPendingEditsAndDeletions() async throws {
        let persistence = try makePersistence()
        let transport = ScriptedShpindexTransport()
        let client = ShpindexInkSyncClient(baseURL: baseURL, bearerToken: "tok", transport: transport, store: persistence)

        let editedId = UUID()
        let deletedId = UUID()

        // Seed tenantA epoch ep1 with shared book and two synced annotations at high old-epoch revs (1000, 1001).
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"book","id":"book-old","rev":999,"deleted":false,
             "data":{"removed":false,"file":{"sha256":"sha-shared","fingerprint":"epub:sha-shared:100"}}},
            {"type":"annotation","id":"\(editedId.uuidString.lowercased())","rev":1000,"deleted":false,
             "data":{"book_id":"book-old","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.2}},
                     "color":"yellow","strokes":[[100,100,200,200]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                     "file_sha256":"sha-shared"}},
            {"type":"annotation","id":"\(deletedId.uuidString.lowercased())","rev":1001,"deleted":false,
             "data":{"book_id":"book-old","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.3}},
                     "color":"blue","strokes":[[300,300,400,400]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                     "file_sha256":"sha-shared"}}
          ],
          "cursor":"i:ep1:tenantA:1001","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":1001
        }
        """)
        _ = try await client.pullChanges()

        // Make pending local edits on `editedId` (2 strokes, green) and pending local delete on `deletedId`.
        let localStrokes = [[100, 100, 200, 200], [5000, 5000, 6000, 5000]]
        let origEditOp = try await persistence.saveLocalInkUpsert(try sampleInkRecord(
            id: editedId, bookId: "book-old", fingerprintKey: "epub:sha-shared:100",
            fileSha256: "sha-shared", color: "green", strokes: localStrokes, rev: 1000
        ))
        let origDeleteOp = try #require(try await persistence.saveLocalInkDelete(
            annotationId: deletedId, bookFingerprintKey: "epub:sha-shared:100",
            bookId: "book-old", fileSha256: "sha-shared"
        ))

        // Pull triggers 410 tenant_and_epoch_changed; new tenantB epoch ep2 snapshot has low revisions (5, 6)
        // for the same book & older server baselines for both `editedId` (1 stroke, yellow) and `deletedId` (live!).
        await transport.enqueueJSON(statusCode: 410, json: #"{"error":"cursor_expired","reason":"tenant_and_epoch_changed"}"#)
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"book","id":"book-new","rev":4,"deleted":false,
             "data":{"removed":false,"file":{"sha256":"sha-shared","fingerprint":"epub:sha-shared:100"}}},
            {"type":"annotation","id":"\(editedId.uuidString.lowercased())","rev":5,"deleted":false,
             "data":{"book_id":"book-new","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.2}},
                     "color":"yellow","strokes":[[100,100,200,200]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                     "file_sha256":"sha-shared"}},
            {"type":"annotation","id":"\(deletedId.uuidString.lowercased())","rev":6,"deleted":false,
             "data":{"book_id":"book-new","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.3}},
                     "color":"blue","strokes":[[300,300,400,400]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                     "file_sha256":"sha-shared"}}
          ],
          "cursor":"i:ep2:tenantB:6","epoch":"ep2","tenant_id":"tenantB","has_more":false,"head_rev":6
        }
        """)
        await transport.enqueueJSON(json: #"{"changes":[],"cursor":"ti:ep2:tenantB:1:6","has_more":false,"head_rev":6}"#)

        let summary = try await client.pullChanges()
        #expect(summary.recoveryReason == .tenantAndEpochChanged)

        // Pending local values for `editedId` MUST be preserved (NOT overwritten by server's older stroke/color),
        // AND its revision MUST be rebased from old-epoch 1000 to new-epoch baseline 5.
        let storedEdited = try #require(try await persistence.fetchInkAnnotation(id: editedId))
        #expect(storedEdited.color == "green")
        #expect(storedEdited.strokes.count == 2)
        #expect(storedEdited.rev == 5)
        #expect(storedEdited.serverBaselineRev == 5)
        #expect(storedEdited.bookId == "book-new")
        #expect(!storedEdited.deleted)

        // Pending local deletion for `deletedId` MUST remain deleted (NOT resurrected to false),
        // AND its revision MUST be rebased from old-epoch 1001 to new-epoch baseline 6.
        let storedDeleted = try #require(try await persistence.fetchInkAnnotation(id: deletedId))
        #expect(storedDeleted.deleted == true)
        #expect(storedDeleted.rev == 6)
        #expect(storedDeleted.serverBaselineRev == 6)

        // Rebuilt outbox must carry fresh op_ids, base_rev == 0, local 2-stroke upsert for `editedId`,
        // and `.delete` action for `deletedId`!
        let rebuiltOps = try await persistence.fetchPendingInkOutboxOps()
        #expect(rebuiltOps.count == 2)
        let rebuiltEdit = try #require(rebuiltOps.first { $0.annotationId == editedId })
        #expect(rebuiltEdit.action == .upsert)
        #expect(rebuiltEdit.opId != origEditOp.opId)
        #expect(rebuiltEdit.baseRev == 0)
        #expect(rebuiltEdit.payload?.color == "green")
        #expect(rebuiltEdit.payload?.strokes.count == 2)

        let rebuiltDelete = try #require(rebuiltOps.first { $0.annotationId == deletedId })
        #expect(rebuiltDelete.action == .delete)
        #expect(rebuiltDelete.opId != origDeleteOp.opId)
        #expect(rebuiltDelete.baseRev == 0)

        // Push the rebuilt outbox in ep2: server applies them at rev 7 and rev 8 (still << old rev 1000).
        await transport.enqueueJSON(json: """
        {
          "results": [
            {"op_id":"\(rebuiltEdit.opId.uuidString.lowercased())","status":"applied","rev":7,"id":"\(editedId.uuidString.lowercased())","book_id":"book-new"},
            {"op_id":"\(rebuiltDelete.opId.uuidString.lowercased())","status":"applied","rev":8,"id":"\(deletedId.uuidString.lowercased())","book_id":"book-new"}
          ],
          "head_rev":8
        }
        """)
        let rebuiltPushSummary = try await client.pushOutbox()
        #expect(rebuiltPushSummary.appliedCount == 2)
        #expect((try await persistence.fetchPendingInkOutboxOps()).isEmpty)

        // After push, stored revs MUST advance to 7 and 8 (NOT remain stuck at old-epoch 1000 / 1001).
        let editedAfterPush = try #require(try await persistence.fetchInkAnnotation(id: editedId))
        #expect(editedAfterPush.rev == 7)
        #expect(editedAfterPush.serverBaselineRev == 7)
        #expect(editedAfterPush.color == "green")
        #expect(editedAfterPush.strokes.count == 2)

        let deletedAfterPush = try #require(try await persistence.fetchInkAnnotation(id: deletedId))
        #expect(deletedAfterPush.rev == 8)
        #expect(deletedAfterPush.serverBaselineRev == 8)
        #expect(deletedAfterPush.deleted == true)
        #expect(deletedAfterPush.serverBaselineDeleted == true)

        // Follow-up local edit MUST enqueue base_rev == 7 (new epoch), NOT old-epoch 1000!
        let followUpStrokes = localStrokes + [[7000, 7000, 8000, 7000]]
        let followUpOp = try await persistence.saveLocalInkUpsert(try sampleInkRecord(
            id: editedId, bookId: "book-new", fingerprintKey: "epub:sha-shared:100",
            fileSha256: "sha-shared", color: "pink", strokes: followUpStrokes, rev: editedAfterPush.rev
        ))
        #expect(followUpOp.baseRev == 7)

        await transport.enqueueJSON(json: """
        {
          "results": [
            {"op_id":"\(followUpOp.opId.uuidString.lowercased())","status":"applied","rev":9,"id":"\(editedId.uuidString.lowercased())","book_id":"book-new"}
          ],
          "head_rev":9
        }
        """)
        let followUpPush = try await client.pushOutbox()
        #expect(followUpPush.appliedCount == 1)

        let followUpReq = try #require(await transport.recordedRequests.last)
        let followUpBody = try #require(followUpReq.body)
        let followUpJSON = try #require(JSONSerialization.jsonObject(with: followUpBody) as? [String: Any])
        #expect(followUpJSON["epoch"] as? String == "ep2")
        let followUpWireOps = try #require(followUpJSON["ops"] as? [[String: Any]])
        #expect(followUpWireOps.count == 1)
        #expect((followUpWireOps[0]["base_rev"] as? Int) == 7)

        // Subsequent incremental pull at rev 10 (still << old rev 1000) MUST apply cleanly (NOT be silently skipped).
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"annotation","id":"\(editedId.uuidString.lowercased())","rev":10,"deleted":false,
             "data":{"book_id":"book-new","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.2}},
                     "color":"purple","strokes":[[900,900,1200,1200]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                     "file_sha256":"sha-shared"}}
          ],
          "cursor":"i:ep2:tenantB:10","epoch":"ep2","tenant_id":"tenantB","has_more":false,"head_rev":10
        }
        """)
        _ = try await client.pullChanges()

        let editedAfterPull = try #require(try await persistence.fetchInkAnnotation(id: editedId))
        #expect(editedAfterPull.color == "purple")
        #expect(editedAfterPull.strokes.count == 1)
        #expect(editedAfterPull.rev == 10)
        #expect(editedAfterPull.serverBaselineRev == 10)
    }

    @Test("P2: same-tenant epoch_changed rebases rev for both seen-pending and unseen-live rows")
    func sameTenantEpochChangedRebasesRevForPendingAndUnseenRows() async throws {
        let persistence = try makePersistence()
        let transport = ScriptedShpindexTransport()
        let client = ShpindexInkSyncClient(baseURL: baseURL, bearerToken: "tok", transport: transport, store: persistence)

        let seenPendingId = UUID()
        let unseenLiveId = UUID()

        // Seed tenantA epoch ep1 at high old-epoch revisions (1000, 1001).
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"book","id":"book-uuid-1","rev":999,"deleted":false,
             "data":{"removed":false,"file":{"sha256":"sha111","fingerprint":"epub:sha111:1024"}}},
            {"type":"annotation","id":"\(seenPendingId.uuidString.lowercased())","rev":1000,"deleted":false,
             "data":{"book_id":"book-uuid-1","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.2}},
                     "color":"yellow","strokes":[[100,100,200,200]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                     "file_sha256":"sha111"}},
            {"type":"annotation","id":"\(unseenLiveId.uuidString.lowercased())","rev":1001,"deleted":false,
             "data":{"book_id":"book-uuid-1","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.4}},
                     "color":"blue","strokes":[[300,300,400,400]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                     "file_sha256":"sha111"}}
          ],
          "cursor":"i:ep1:tenantA:1001","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":1001
        }
        """)
        _ = try await client.pullChanges()

        // Make a pending local edit on `seenPendingId`. `unseenLiveId` has no pending op,
        // but will be absent from the restored ep2 snapshot and re-enqueued.
        _ = try await persistence.saveLocalInkUpsert(try sampleInkRecord(
            id: seenPendingId, color: "green", strokes: [[100, 100, 200, 200], [4000, 4000, 5000, 4000]], rev: 1000
        ))

        // Same-tenant 410 epoch_changed: snapshot contains `seenPendingId` at rev 5, omits `unseenLiveId`.
        await transport.enqueueJSON(statusCode: 410, json: #"{"error":"cursor_expired","reason":"epoch_changed"}"#)
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"book","id":"book-uuid-1","rev":4,"deleted":false,
             "data":{"removed":false,"file":{"sha256":"sha111","fingerprint":"epub:sha111:1024"}}},
            {"type":"annotation","id":"\(seenPendingId.uuidString.lowercased())","rev":5,"deleted":false,
             "data":{"book_id":"book-uuid-1","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.2}},
                     "color":"yellow","strokes":[[100,100,200,200]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                     "file_sha256":"sha111"}}
          ],
          "cursor":"i:ep2:tenantA:5","epoch":"ep2","tenant_id":"tenantA","has_more":false,"head_rev":5
        }
        """)

        let res = try await client.pullChanges()
        #expect(res.recoveryReason == .epochChanged)

        // Both rows MUST have new-epoch revisions while preserving local payloads.
        let seenRow = try #require(try await persistence.fetchInkAnnotation(id: seenPendingId))
        #expect(seenRow.color == "green")
        #expect(seenRow.strokes.count == 2)
        #expect(seenRow.rev == 5)
        #expect(seenRow.serverBaselineRev == 5)

        let unseenRow = try #require(try await persistence.fetchInkAnnotation(id: unseenLiveId))
        #expect(unseenRow.color == "blue")
        #expect(unseenRow.rev == 0)
        #expect(unseenRow.serverBaselineRev == 0)

        // Push rebuilt ops at rev 6 and rev 7.
        let rebuiltOps = try await persistence.fetchPendingInkOutboxOps()
        #expect(rebuiltOps.count == 2)
        let seenOp = try #require(rebuiltOps.first { $0.annotationId == seenPendingId })
        let unseenOp = try #require(rebuiltOps.first { $0.annotationId == unseenLiveId })

        await transport.enqueueJSON(json: """
        {
          "results": [
            {"op_id":"\(seenOp.opId.uuidString.lowercased())","status":"applied","rev":6,"id":"\(seenPendingId.uuidString.lowercased())","book_id":"book-uuid-1"},
            {"op_id":"\(unseenOp.opId.uuidString.lowercased())","status":"applied","rev":7,"id":"\(unseenLiveId.uuidString.lowercased())","book_id":"book-uuid-1"}
          ],
          "head_rev":7
        }
        """)
        let pushSummary = try await client.pushOutbox()
        #expect(pushSummary.appliedCount == 2)

        // Next local edit on `unseenLiveId` MUST use base_rev == 7 (not 1001).
        let editUnseenOp = try await persistence.saveLocalInkUpsert(try sampleInkRecord(
            id: unseenLiveId, color: "orange", strokes: [[300, 300, 400, 400]], rev: 7
        ))
        #expect(editUnseenOp.baseRev == 7)

        // Next incremental pull on `seenPendingId` at rev 8 MUST apply cleanly (not be skipped by 1000).
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"annotation","id":"\(seenPendingId.uuidString.lowercased())","rev":8,"deleted":false,
             "data":{"book_id":"book-uuid-1","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.2}},
                     "color":"pink","strokes":[[700,700,800,800]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                     "file_sha256":"sha111"}}
          ],
          "cursor":"i:ep2:tenantA:8","epoch":"ep2","tenant_id":"tenantA","has_more":false,"head_rev":8
        }
        """)
        _ = try await client.pullChanges()

        let seenAfterPull = try #require(try await persistence.fetchInkAnnotation(id: seenPendingId))
        #expect(seenAfterPull.color == "pink")
        #expect(seenAfterPull.rev == 8)
        #expect(seenAfterPull.serverBaselineRev == 8)
    }

    @Test("P2 (fix3): epoch recovery followed by tenant_changed before push evicts rebased old-tenant ink even when book is retained")
    func epochRecoveryThenTenantChangedEvictsRebasedOldTenantInkOnRetainedBook() async throws {
        let persistence = try makePersistence()
        let transport = ScriptedShpindexTransport()
        let client = ShpindexInkSyncClient(baseURL: baseURL, bearerToken: "tok", transport: transport, store: persistence)

        let oldSyncedId = UUID()
        let localOnlyOnRetainedBookId = UUID()

        // Seed tenantA epoch ep1 with book-uuid-1 and one synced annotation at high rev 1001.
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"book","id":"book-uuid-1","rev":999,"deleted":false,
             "data":{"removed":false,"file":{"sha256":"sha111","fingerprint":"epub:sha111:1024"}}},
            {"type":"annotation","id":"\(oldSyncedId.uuidString.lowercased())","rev":1001,"deleted":false,
             "data":{"book_id":"book-uuid-1","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.4}},
                     "color":"blue","strokes":[[300,300,400,400]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                     "file_sha256":"sha111"}}
          ],
          "cursor":"i:ep1:tenantA:1001","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":1001
        }
        """)
        _ = try await client.pullChanges()

        // Also create a truly never-synced local annotation on the same book.
        _ = try await persistence.saveLocalInkUpsert(try sampleInkRecord(
            id: localOnlyOnRetainedBookId, bookId: "book-uuid-1",
            fingerprintKey: "epub:sha111:1024", fileSha256: "sha111", color: "orange", rev: 0
        ))

        // Step 1: Same-tenant epoch_changed (ep1 -> ep2, still tenantA).
        // Restored snapshot retains book-uuid-1, omits oldSyncedId (so its revs rebase to 0 and an upsert is queued).
        await transport.enqueueJSON(statusCode: 410, json: #"{"error":"cursor_expired","reason":"epoch_changed"}"#)
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"book","id":"book-uuid-1","rev":4,"deleted":false,
             "data":{"removed":false,"file":{"sha256":"sha111","fingerprint":"epub:sha111:1024"}}}
          ],
          "cursor":"i:ep2:tenantA:4","epoch":"ep2","tenant_id":"tenantA","has_more":false,"head_rev":4
        }
        """)
        let epochSummary = try await client.pullChanges()
        #expect(epochSummary.recoveryReason == .epochChanged)

        let rebasedOld = try #require(try await persistence.fetchInkAnnotation(id: oldSyncedId))
        #expect(rebasedOld.rev == 0)
        #expect(rebasedOld.serverBaselineRev == 0)
        #expect(rebasedOld.hasSynced == true)
        #expect(rebasedOld.syncedTenantId == "tenantA")
        let localAfterEpoch = try #require(try await persistence.fetchInkAnnotation(id: localOnlyOnRetainedBookId))
        #expect(localAfterEpoch.hasSynced == false)
        #expect(localAfterEpoch.syncedTenantId == nil)
        let opsAfterEpoch = try await persistence.fetchPendingInkOutboxOps()
        #expect(Set(opsAfterEpoch.map(\.annotationId)) == Set([oldSyncedId, localOnlyOnRetainedBookId]))

        // Step 2: BEFORE the rebuilt push runs, tenant changes (tenantA -> tenantB).
        // book-uuid-1 stays available under the SAME book ID, while oldSyncedId is absent from tenantB.
        await transport.enqueueJSON(statusCode: 410, json: #"{"error":"cursor_expired","reason":"tenant_changed"}"#)
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"book","id":"book-uuid-1","rev":10,"deleted":false,
             "data":{"removed":false,"file":{"sha256":"sha111","fingerprint":"epub:sha111:1024"}}}
          ],
          "cursor":"i:ep2:tenantB:10","epoch":"ep2","tenant_id":"tenantB","has_more":false,"head_rev":10
        }
        """)
        await transport.enqueueJSON(json: #"{"changes":[],"cursor":"ti:ep2:tenantB:1:10","has_more":false,"head_rev":10}"#)

        let tenantSummary = try await client.pullChanges()
        #expect(tenantSummary.recoveryReason == .tenantChanged)

        // Old-tenant row MUST be evicted despite its rebased zero revisions; truly never-synced row survives.
        #expect(try await persistence.fetchInkAnnotation(id: oldSyncedId) == nil)
        #expect(try await persistence.fetchInkAnnotation(id: localOnlyOnRetainedBookId) != nil)

        let opsAfterTenant = try await persistence.fetchPendingInkOutboxOps()
        #expect(opsAfterTenant.map(\.annotationId) == [localOnlyOnRetainedBookId])

        // Step 3: Push outbox into tenantB — old-tenant row MUST NOT be uploaded.
        await transport.enqueue { request in
            let body = request.body ?? Data()
            let json = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
            let ops = (json["ops"] as? [[String: Any]]) ?? []
            let results: [[String: Any]] = ops.enumerated().map { idx, op in
                [
                    "op_id": op["op_id"] as? String ?? "",
                    "status": "applied",
                    "rev": 11 + idx,
                    "id": op["id"] as? String ?? "",
                    "book_id": "book-uuid-1",
                ]
            }
            let respData = try JSONSerialization.data(withJSONObject: ["results": results, "head_rev": 11 + ops.count])
            return ShpindexHTTPResponse(statusCode: 200, body: respData)
        }

        let pushSummary = try await client.pushOutbox()
        #expect(pushSummary.appliedCount == 1)

        let pushReq = try #require(await transport.recordedRequests.last)
        let pushBody = try #require(pushReq.body)
        let pushJSON = try #require(JSONSerialization.jsonObject(with: pushBody) as? [String: Any])
        let pushedOps = try #require(pushJSON["ops"] as? [[String: Any]])
        #expect(pushedOps.count == 1)
        #expect(pushedOps[0]["id"] as? String == localOnlyOnRetainedBookId.uuidString.lowercased())
    }

    @Test("P2 (fix3): epoch recovery followed by push-triggered tenant_and_epoch_changed evicts rebased old-tenant ink on retained book")
    func epochRecoveryThenPushTriggeredTenantSwitchEvictsRebasedOldTenantInkOnRetainedBook() async throws {
        let persistence = try makePersistence()
        let transport = ScriptedShpindexTransport()
        let client = ShpindexInkSyncClient(baseURL: baseURL, bearerToken: "tok", transport: transport, store: persistence)

        let oldSyncedId = UUID()

        // Seed tenantA epoch ep1 with book-uuid-1 and one synced annotation.
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"book","id":"book-uuid-1","rev":999,"deleted":false,
             "data":{"removed":false,"file":{"sha256":"sha111","fingerprint":"epub:sha111:1024"}}},
            {"type":"annotation","id":"\(oldSyncedId.uuidString.lowercased())","rev":1001,"deleted":false,
             "data":{"book_id":"book-uuid-1","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.4}},
                     "color":"blue","strokes":[[300,300,400,400]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                     "file_sha256":"sha111"}}
          ],
          "cursor":"i:ep1:tenantA:1001","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":1001
        }
        """)
        _ = try await client.pullChanges()

        // Step 1: Same-tenant epoch recovery (ep1 -> ep2, tenantA) omits oldSyncedId and rebases its revisions to 0.
        await transport.enqueueJSON(statusCode: 410, json: #"{"error":"cursor_expired","reason":"epoch_changed"}"#)
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"book","id":"book-uuid-1","rev":4,"deleted":false,
             "data":{"removed":false,"file":{"sha256":"sha111","fingerprint":"epub:sha111:1024"}}}
          ],
          "cursor":"i:ep2:tenantA:4","epoch":"ep2","tenant_id":"tenantA","has_more":false,"head_rev":4
        }
        """)
        _ = try await client.pullChanges()
        #expect((try await persistence.fetchPendingInkOutboxOps()).map(\.annotationId) == [oldSyncedId])

        // Step 2: Push hits 410 epoch_changed; full snapshot returns tenantB / ep3 with book-uuid-1 retained & oldSyncedId absent.
        await transport.enqueueJSON(statusCode: 410, json: #"{"error":"cursor_expired","reason":"epoch_changed"}"#)
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"book","id":"book-uuid-1","rev":2,"deleted":false,
             "data":{"removed":false,"file":{"sha256":"sha111","fingerprint":"epub:sha111:1024"}}}
          ],
          "cursor":"i:ep3:tenantB:2","epoch":"ep3","tenant_id":"tenantB","has_more":false,"head_rev":2
        }
        """)
        await transport.enqueueJSON(json: #"{"changes":[],"cursor":"ti:ep3:tenantB:1:2","has_more":false,"head_rev":2}"#)

        let pushResult = try await client.pushOutbox()
        #expect(pushResult.triggeredEpochRecovery)
        #expect(pushResult.triggeredTenantAndEpochRecovery)
        #expect(pushResult.appliedCount == 0)

        // Old-tenant row and its pending op MUST be evicted, with NO retry POST to tenantB.
        #expect(try await persistence.fetchInkAnnotation(id: oldSyncedId) == nil)
        #expect((try await persistence.fetchPendingInkOutboxOps()).isEmpty)
        let pushRequests = (await transport.recordedRequests).filter { $0.method == "POST" && $0.url.path.hasSuffix("/v1/sync/push") }
        #expect(pushRequests.count == 1)
    }

    @Test("Finding #5: incremental pull preserves pending local values and deletions over server echoes while tracking baseline", .disabled(if: isFastPlanPreiOS27, "SwiftData InkAnnotation.deleted collides with NSManagedObject.isDeleted on iOS < 27"))
    func incrementalPullPreservesPendingValuesOverEchoesAndTracksBaseline() async throws {
        let persistence = try makePersistence()
        let transport = ScriptedShpindexTransport()
        let client = ShpindexInkSyncClient(baseURL: baseURL, bearerToken: "tok", transport: transport, store: persistence)

        let editedId = UUID()
        let deletedId = UUID()

        // Seed `deletedId` at rev 10, then delete it locally (pending delete op).
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"book","id":"book-uuid-1","rev":10,"deleted":false,
             "data":{"removed":false,"file":{"sha256":"sha111","fingerprint":"epub:sha111:1024"}}},
            {"type":"annotation","id":"\(deletedId.uuidString.lowercased())","rev":10,"deleted":false,
             "data":{"book_id":"book-uuid-1","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.1}},
                     "color":"pink","strokes":[[100,100,200,200]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                     "file_sha256":"sha111"}}
          ],
          "cursor":"i:ep1:tenantA:10","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":10
        }
        """)
        _ = try await client.pullChanges()

        // Create `editedId` locally with stroke 1 (rev 0), simulate lost push response, then add stroke 2!
        let op1 = try await persistence.saveLocalInkUpsert(try sampleInkRecord(
            id: editedId, strokes: [[100, 100, 200, 200]], rev: 0
        ))
        let op2 = try await persistence.saveLocalInkUpsert(try sampleInkRecord(
            id: editedId, strokes: [[100, 100, 200, 200], [3000, 3000, 4000, 3000]], rev: 0
        ))
        let opDel = try #require(try await persistence.saveLocalInkDelete(
            annotationId: deletedId, bookFingerprintKey: "epub:sha111:1024",
            bookId: "book-uuid-1", fileSha256: "sha111"
        ))

        // Incremental pull delivers server echo for `op1` at rev 20 (ONLY stroke 1) AND a newer live rev 21 for `deletedId`!
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"annotation","id":"\(editedId.uuidString.lowercased())","rev":20,"deleted":false,
             "data":{"book_id":"book-uuid-1","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.42}},
                     "color":"yellow","strokes":[[100,100,200,200]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                     "file_sha256":"sha111"}},
            {"type":"annotation","id":"\(deletedId.uuidString.lowercased())","rev":21,"deleted":false,
             "data":{"book_id":"book-uuid-1","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.1}},
                     "color":"orange","strokes":[[900,900,1000,1000]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                     "file_sha256":"sha111"}}
          ],
          "cursor":"i:ep1:tenantA:21","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":21
        }
        """)
        _ = try await client.pullChanges()

        // Local 2-stroke payload MUST NOT be overwritten by the 1-stroke server echo at rev 20;
        // server baseline rev MUST advance to 20 separately.
        let editedAfterPull = try #require(try await persistence.fetchInkAnnotation(id: editedId))
        #expect(editedAfterPull.strokes.count == 2)
        #expect(editedAfterPull.rev == 0)
        #expect(editedAfterPull.serverBaselineRev == 20)

        // Local pending deletion MUST NOT be resurrected; baseline rev tracks 21.
        let deletedAfterPull = try #require(try await persistence.fetchInkAnnotation(id: deletedId))
        #expect(deletedAfterPull.deleted == true)
        #expect(deletedAfterPull.serverBaselineRev == 21)

        // Now push succeeds for op1 (rev 20), op2 (rev 22), and opDel (rev 23).
        await transport.enqueueJSON(json: """
        {
          "results": [
            {"op_id":"\(op1.opId.uuidString.lowercased())","status":"applied","rev":20,"id":"\(editedId.uuidString.lowercased())","book_id":"book-uuid-1"},
            {"op_id":"\(op2.opId.uuidString.lowercased())","status":"applied","rev":22,"id":"\(editedId.uuidString.lowercased())","book_id":"book-uuid-1"},
            {"op_id":"\(opDel.opId.uuidString.lowercased())","status":"applied","rev":23,"id":"\(deletedId.uuidString.lowercased())","book_id":"book-uuid-1"}
          ],
          "head_rev":23
        }
        """)
        let pushSummary = try await client.pushOutbox()
        #expect(pushSummary.appliedCount == 3)

        let editedFinal = try #require(try await persistence.fetchInkAnnotation(id: editedId))
        #expect(editedFinal.strokes.count == 2)
        #expect(editedFinal.rev == 22)
        #expect(editedFinal.serverBaselineRev == 22)
    }

    @Test("Finding #8: same-tenant epoch_changed recovery applies authoritative snapshot tombstones", .disabled(if: isFastPlanPreiOS27, "SwiftData InkAnnotation.deleted collides with NSManagedObject.isDeleted on iOS < 27"))
    func sameTenantEpochRecoveryAppliesAuthoritativeTombstones() async throws {
        let persistence = try makePersistence()
        let transport = ScriptedShpindexTransport()
        let client = ShpindexInkSyncClient(baseURL: baseURL, bearerToken: "tok", transport: transport, store: persistence)

        let tombstonedId = UUID()
        let survivingId = UUID()

        // Seed tenantA epoch ep1 with two live annotations (no pending outbox ops).
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"book","id":"book-uuid-1","rev":10,"deleted":false,
             "data":{"removed":false,"file":{"sha256":"sha111","fingerprint":"epub:sha111:1024"}}},
            {"type":"annotation","id":"\(tombstonedId.uuidString.lowercased())","rev":11,"deleted":false,
             "data":{"book_id":"book-uuid-1","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.2}},
                     "color":"yellow","strokes":[[100,100,200,200]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                     "file_sha256":"sha111"}},
            {"type":"annotation","id":"\(survivingId.uuidString.lowercased())","rev":12,"deleted":false,
             "data":{"book_id":"book-uuid-1","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.5}},
                     "color":"green","strokes":[[300,300,400,400]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                     "file_sha256":"sha111"}}
          ],
          "cursor":"i:ep1:tenantA:12","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":12
        }
        """)
        _ = try await client.pullChanges()
        #expect((try await persistence.fetchLiveInkAnnotations(bookFingerprintKey: "epub:sha111:1024")).count == 2)

        // Same-tenant epoch_changed recovery: snapshot tombstones `tombstonedId` and keeps `survivingId`.
        await transport.enqueueJSON(statusCode: 410, json: #"{"error":"cursor_expired","reason":"epoch_changed"}"#)
        await transport.enqueueJSON(json: """
        {
          "changes": [
            {"type":"book","id":"book-uuid-1","rev":5,"deleted":false,
             "data":{"removed":false,"file":{"sha256":"sha111","fingerprint":"epub:sha111:1024"}}},
            {"type":"annotation","id":"\(tombstonedId.uuidString.lowercased())","rev":7,"deleted":true,
             "data":{"book_id":"book-uuid-1"}},
            {"type":"annotation","id":"\(survivingId.uuidString.lowercased())","rev":8,"deleted":false,
             "data":{"book_id":"book-uuid-1","kind":"ink",
                     "locator":{"href":"OEBPS/ch01.xhtml","type":"application/xhtml+xml","locations":{"progression":0.5}},
                     "color":"green","strokes":[[300,300,400,400]],"opacity":0.35,"width":0.03,
                     "layout":{"aspect_ratio":0.65,"font_size":18.0,"layout_id":"readium-epub-paginated-v1"},
                     "file_sha256":"sha111"}}
          ],
          "cursor":"i:ep2:tenantA:8","epoch":"ep2","tenant_id":"tenantA","has_more":false,"head_rev":8
        }
        """)

        let summary = try await client.pullChanges()
        #expect(summary.recoveryReason == .epochChanged)

        // Authoritative tombstone MUST mark `tombstonedId` deleted so live queries stop displaying it!
        let tombRow = try #require(try await persistence.fetchInkAnnotation(id: tombstonedId))
        #expect(tombRow.deleted == true)
        #expect(tombRow.rev == 7)
        #expect(tombRow.serverBaselineDeleted == true)

        let liveAfter = try await persistence.fetchLiveInkAnnotations(bookFingerprintKey: "epub:sha111:1024")
        #expect(liveAfter.map(\.id) == [survivingId])
        #expect((try await persistence.fetchPendingInkOutboxOps()).isEmpty)
    }

    @Test("Finding #6: push batching bounds encoded request bytes under cap and drains all batches")
    func pushBatchingRespectsEncodedByteCap() async throws {
        #expect(ShpindexInkSyncClient.defaultMaxPushRequestBytes == 4 * 1024 * 1024)

        let persistence = try makePersistence()
        let transport = ScriptedShpindexTransport()
        let byteCap = 40_000
        let client = ShpindexInkSyncClient(
            baseURL: baseURL,
            bearerToken: "tok",
            transport: transport,
            store: persistence,
            maxPushBatchSize: 500,
            maxPushRequestBytes: byteCap
        )

        // Build 6 valid ink records, each with a 1500-point stroke (~15 KiB JSON each).
        // Total encoded size (~90 KiB) exceeds `byteCap` (40 KiB), so push MUST split into >= 3 requests.
        let largeFlatCoords: [Int] = (0..<1500).flatMap { i in [(i * 7) % 10_000, (i * 11) % 10_000] }
        for _ in 0..<6 {
            _ = try await persistence.saveLocalInkUpsert(try sampleInkRecord(
                id: UUID(), strokes: [largeFlatCoords], rev: 0
            ))
        }

        // Dynamic handler marks every op in each received batch as applied.
        for batchNum in 1...6 {
            await transport.enqueue { request in
                let body = request.body ?? Data()
                let json = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
                let ops = (json["ops"] as? [[String: Any]]) ?? []
                let results: [[String: Any]] = ops.enumerated().map { idx, op in
                    [
                        "op_id": op["op_id"] as? String ?? "",
                        "status": "applied",
                        "rev": batchNum * 100 + idx,
                        "id": op["id"] as? String ?? "",
                        "book_id": "book-uuid-1",
                    ]
                }
                let respData = try JSONSerialization.data(withJSONObject: ["results": results, "head_rev": batchNum * 100 + ops.count])
                return ShpindexHTTPResponse(statusCode: 200, body: respData)
            }
        }

        let summary = try await client.pushOutbox()
        #expect(summary.appliedCount == 6)
        #expect((try await persistence.fetchPendingInkOutboxOps()).isEmpty)

        let requests = await transport.recordedRequests
        #expect(requests.count >= 3)
        for req in requests {
            let body = try #require(req.body)
            #expect(body.count <= byteCap)
        }
    }
}
