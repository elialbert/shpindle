// Purpose: Task 0227 — a reply to a highlight is the user's own highlight with
// `reply_to`: persisted (and across relaunch), pushed on create only, pulled onto a
// second device, never sent on edits, gone with its tombstone, and nil for rows
// without it or with a malformed one.

import Foundation
import SwiftData
import Testing
@testable import Shpindle

@Suite("Highlight replies: model and sync (task 0227)")
struct ShpindexAnnotationReplyTests {

    private let baseURL = URL(string: "https://sync.example.test")!
    private let serverBookId = "6f1c2a8e-0b7d-4f43-9a51-3c0de2b1a777"
    private let sha = String(repeating: "e", count: 64)
    private var fingerprint: DocumentFingerprint {
        DocumentFingerprint(contentSHA256: sha, fileByteCount: 4096, format: .epub)
    }
    private var bookKey: String { fingerprint.canonicalKey }
    private let root = AnnotationReplyTo(
        userId: "0E1D2C3B-4A59-4687-8796-A5B4C3D2E1F0", annotationId: "11111111-2222-4333-8444-555555555555")!

    private func makeDevice(container: ModelContainer? = nil) async throws -> PersistenceActor {
        let persistence = PersistenceActor(modelContainer: try container ?? PersistenceTestHelper.makeContainer())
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

    private func client(_ p: PersistenceActor, _ server: ShpindexAnnotationFakeServer, _ device: String) -> ShpindexInkSyncClient {
        ShpindexInkSyncClient(
            baseURL: baseURL, bearerToken: "tok",
            transport: ShpindexAnnotationDeviceTransport(server: server, device: device), store: p)
    }

    private func makeServer() async -> ShpindexAnnotationFakeServer {
        let server = ShpindexAnnotationFakeServer()
        await server.addBook(id: serverBookId, sha: sha, fingerprint: bookKey)
        return server
    }

    private func ops(_ server: ShpindexAnnotationFakeServer) async throws -> [[String: Any]] {
        let bytes = try await server.opsJSON()
        return (try JSONSerialization.jsonObject(with: Data(bytes))) as? [[String: Any]] ?? []
    }

    private var locator: Shpindle.Locator {
        Shpindle.Locator(
            bookFingerprint: fingerprint, href: "OEBPS/ch09.xhtml", progression: 0.4, totalProgression: 0.5,
            cfi: nil, page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: "nobody spoke", textContextBefore: "and then ", textContextAfter: " at all")
    }

    private func addReply(_ p: PersistenceActor, note: String = "I agree") async throws -> HighlightRecord {
        try await p.addReplyHighlight(
            replyTo: root, locator: locator, anchor: nil, selectedText: "nobody spoke",
            color: "pink", note: note, toBookWithKey: bookKey)
    }

    @Test("reply_to ids are UUIDs, stored lowercased; anything else is nil")
    func replyToValidation() {
        #expect(root.userId == "0e1d2c3b-4a59-4687-8796-a5b4c3d2e1f0")
        #expect(AnnotationReplyTo(userId: "sara", annotationId: root.annotationId) == nil)
        #expect(AnnotationReplyTo(wire: nil) == nil)
        #expect(AnnotationReplyTo(wire: NSNull()) == nil)
        #expect(AnnotationReplyTo(wire: ["user_id": root.userId]) == nil)
        #expect(AnnotationReplyTo(wire: ["user_id": root.userId, "annotation_id": 7]) == nil)
        #expect(AnnotationReplyTo(wire: ["user_id": root.userId, "annotation_id": root.annotationId]) == root)
        let data = try? JSONEncoder().encode(root)
        #expect(data.flatMap { try? JSONDecoder().decode(AnnotationReplyTo.self, from: $0) } == root)
        let bad = Data(#"{"userId":"x","annotationId":"y"}"#.utf8)
        #expect((try? JSONDecoder().decode(AnnotationReplyTo.self, from: bad)) == nil)
    }

    @Test("A reply is a new highlight every time, keeps its reply_to, and plain highlights have none")
    func replyIsItsOwnHighlight() async throws {
        let device = try await makeDevice()
        let first = try await addReply(device)
        let second = try await addReply(device, note: "me too")
        let plain = try await device.addHighlight(
            locator: locator, selectedText: "nobody spoke", color: "yellow", note: nil, toBookWithKey: bookKey)
        #expect(first.highlightId != second.highlightId)
        let rows = try await device.fetchHighlights(forBookWithKey: bookKey)
        #expect(rows.count == 3)
        #expect(rows.first { $0.highlightId == first.highlightId }?.replyTo == root)
        #expect(rows.first { $0.highlightId == second.highlightId }?.note == "me too")
        #expect(rows.first { $0.highlightId == plain.highlightId }?.replyTo == nil)
        #expect(try await device.highlight(withID: first.highlightId, forBookWithKey: bookKey)?.replyTo == root)
    }

    @Test("reply_to survives relaunch (disk store reopened)")
    func replySurvivesRelaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = ModelConfiguration(url: directory.appendingPathComponent("default.store"))
        let id: UUID
        do {
            let device = try await makeDevice(
                container: try ModelContainer(for: Schema(SchemaV18.models), configurations: [configuration]))
            id = try await addReply(device).highlightId
        }
        let reopened = PersistenceActor(modelContainer: try ModelContainerFactory.makeContainer(
            schema: Schema(SchemaV18.models), configuration: configuration))
        let rows = try await reopened.fetchHighlights(forBookWithKey: bookKey)
        #expect(rows.map(\.highlightId) == [id])
        #expect(rows.first?.replyTo == root)
    }

    @Test("The create pushes reply_to; a later note edit does not resend it")
    func pushCarriesReplyToOnCreateOnly() async throws {
        let server = await makeServer()
        let device = try await makeDevice()
        let reply = try await addReply(device)
        _ = try await client(device, server, "device-a").syncAll()

        let creates = try await ops(server)
        #expect(creates.count == 1)
        let fields = creates.first?["fields"] as? [String: Any]
        #expect(fields?["reply_to"] as? [String: String] == [
            "user_id": root.userId, "annotation_id": root.annotationId,
        ])
        #expect(fields?["kind"] as? String == "highlight")
        #expect(fields?["note"] as? String == "I agree")
        #expect(fields?["color"] as? String == "pink")
        #expect(await server.row(reply.highlightId)?.highlightText == "nobody spoke")

        await server.clearPushedOps()
        try await device.updateHighlightNote(highlightId: reply.highlightId, note: "on second thought")
        _ = try await client(device, server, "device-a").syncAll()
        let edits = try await ops(server)
        #expect(edits.count == 1)
        let editFields = edits.first?["fields"] as? [String: Any]
        #expect(editFields?["note"] as? String == "on second thought")
        #expect(editFields?.keys.contains("reply_to") == false)
        #expect(try await device.fetchHighlights(forBookWithKey: bookKey).first?.replyTo == root)
    }

    @Test("A plain highlight's create never carries reply_to")
    func plainCreateHasNoReplyTo() async throws {
        let server = await makeServer()
        let device = try await makeDevice()
        _ = try await device.addHighlight(
            locator: locator, selectedText: "nobody spoke", color: "yellow", note: nil, toBookWithKey: bookKey)
        _ = try await client(device, server, "device-a").syncAll()
        let fields = try await ops(server).first?["fields"] as? [String: Any]
        #expect(fields != nil)
        #expect(fields?.keys.contains("reply_to") == false)
    }

    @Test("An offline reply is queued and pushed by the next sync")
    func offlineReplySyncsLater() async throws {
        let server = await makeServer()
        let device = try await makeDevice()
        let reply = try await addReply(device)
        let offline = ShpindexInkSyncClient(
            baseURL: baseURL, bearerToken: "tok", transport: FailingTransport(), store: device)
        _ = try? await offline.syncAll()
        #expect(try await ops(server).isEmpty)
        _ = try await client(device, server, "device-a").syncAll()
        let fields = try await ops(server).first?["fields"] as? [String: Any]
        #expect((fields?["reply_to"] as? [String: String])?["annotation_id"] == root.annotationId)
        #expect(await server.row(reply.highlightId)?.note == "I agree")
    }

    @Test("A second device pulls the reply with its reply_to; the tombstone removes it and its link")
    func secondDeviceRoundTrip() async throws {
        let server = await makeServer()
        let phone = try await makeDevice()
        let tablet = try await makeDevice()
        let reply = try await addReply(phone)
        _ = try await client(phone, server, "phone").syncAll()
        _ = try await client(tablet, server, "tablet").syncAll()

        let pulled = try await tablet.fetchHighlights(forBookWithKey: bookKey)
        #expect(pulled.map(\.highlightId) == [reply.highlightId])
        #expect(pulled.first?.replyTo == root)
        #expect(pulled.first?.note == "I agree")
        #expect(pulled.first?.selectedText == "nobody spoke")

        try await phone.removeHighlight(highlightId: reply.highlightId)
        #expect(try await phone.replyLinkCount() == 0)
        _ = try await client(phone, server, "phone").syncAll()
        _ = try await client(tablet, server, "tablet").syncAll()
        #expect(try await tablet.fetchHighlights(forBookWithKey: bookKey).isEmpty)
        #expect(try await tablet.replyLinkCount() == 0)
    }

    @Test("Pulled rows: no reply_to, null, or malformed all give a plain highlight")
    func pulledWithoutReplyTo() async throws {
        for value in ["", #","reply_to":null"#, #","reply_to":{"user_id":"nope","annotation_id":"x"}"#] {
            let device = try await makeDevice()
            let id = UUID()
            let page = """
            {"changes":[
              {"type":"book","id":"\(serverBookId)","rev":1,"deleted":false,
               "data":{"removed":false,"file":{"sha256":"\(sha)","fingerprint":"\(bookKey)"}}},
              {"type":"annotation","id":"\(id.uuidString.lowercased())","rev":5,"deleted":false,
               "data":{"book_id":"\(serverBookId)","kind":"highlight",
                       "locator":{"href":"OEBPS/ch09.xhtml","locations":{"progression":0.42},
                                  "text":{"highlight":"nobody spoke"}},
                       "color":"pink","note":"n"\(value),
                       "file_sha256":"\(sha)","client_created_at":"2026-12-04T22:40:51Z"}}
            ],"cursor":"i:ep1:tenantA:5","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":5}
            """
            let sync = ShpindexInkSyncClient(
                baseURL: baseURL, bearerToken: "tok", transport: ScriptedPullTransport(pages: [page]), store: device)
            _ = try await sync.pullChanges()
            let rows = try await device.fetchHighlights(forBookWithKey: bookKey)
            #expect(rows.count == 1)
            #expect(rows.first?.replyTo == nil)
        }
    }

    @Test("A highlight synced before reply_to was known picks it up from the next pull")
    func existingRowGainsReplyTo() async throws {
        let device = try await makeDevice()
        let id = UUID()
        func page(rev: Int, replyTo: String) -> String {
            """
            {"changes":[
              {"type":"book","id":"\(serverBookId)","rev":1,"deleted":false,
               "data":{"removed":false,"file":{"sha256":"\(sha)","fingerprint":"\(bookKey)"}}},
              {"type":"annotation","id":"\(id.uuidString.lowercased())","rev":\(rev),"deleted":false,
               "data":{"book_id":"\(serverBookId)","kind":"highlight",
                       "locator":{"href":"OEBPS/ch09.xhtml","locations":{"progression":0.42},
                                  "text":{"highlight":"nobody spoke"}},
                       "color":"pink","note":"n"\(replyTo),
                       "file_sha256":"\(sha)","client_created_at":"2026-12-04T22:40:51Z"}}
            ],"cursor":"i:ep1:tenantA:\(rev)","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":\(rev)}
            """
        }
        let wire = #","reply_to":{"user_id":"\#(root.userId)","annotation_id":"\#(root.annotationId)"}"#
        let sync = ShpindexInkSyncClient(
            baseURL: baseURL, bearerToken: "tok",
            transport: ScriptedPullTransport(pages: [page(rev: 5, replyTo: ""), page(rev: 6, replyTo: wire)]),
            store: device)
        _ = try await sync.pullChanges()
        #expect(try await device.fetchHighlights(forBookWithKey: bookKey).first?.replyTo == nil)
        _ = try await sync.pullChanges()
        #expect(try await device.fetchHighlights(forBookWithKey: bookKey).first?.replyTo == root)
    }
}

private struct FailingTransport: ShpindexHTTPTransport {
    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        throw URLError(.notConnectedToInternet)
    }
}

extension PersistenceActor {
    func replyLinkCount() throws -> Int {
        try ModelContext(modelContainer).fetchCount(FetchDescriptor<HighlightReplyLink>())
    }
}
