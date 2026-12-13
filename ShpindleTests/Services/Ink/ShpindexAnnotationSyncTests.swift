// Purpose: Highlight, note and bookmark sync with Shpindex (task 0095): push of
// creates, edits and deletes (booksync §7.3), pull into the local stores without
// duplicates (§7.2, §16.4), field-level conflicts (§8), tombstones (§9),
// backfill of pre-existing annotations once per account, and a two-device round
// trip through an in-memory server.

import Foundation
import SwiftData
import Testing
@testable import Shpindle

@Suite("Shpindex highlight, note and bookmark sync (task 0095)")
struct ShpindexAnnotationSyncTests {

    private let baseURL = URL(string: "https://sync.example.test")!
    private let serverBookId = "6f1c2a8e-0b7d-4f43-9a51-3c0de2b1a777"
    private let sha = String(repeating: "d", count: 64)

    private var fingerprint: DocumentFingerprint {
        DocumentFingerprint(contentSHA256: sha, fileByteCount: 4096, format: .epub)
    }

    private var bookKey: String { fingerprint.canonicalKey }

    // MARK: - Fixtures

    private func makeServer() async -> ShpindexAnnotationFakeServer {
        let server = ShpindexAnnotationFakeServer()
        await server.addBook(id: serverBookId, sha: sha, fingerprint: bookKey)
        return server
    }

    private func makeDevice(linked: Bool = true, container: ModelContainer? = nil) async throws -> PersistenceActor {
        let persistence = PersistenceActor(modelContainer: try container ?? PersistenceTestHelper.makeContainer())
        _ = try await PersistenceTestHelper.insertBook(persistence: persistence, sha: sha, byteCount: 4096)
        #expect(try await persistence.prepareInkSyncAccount("acct", reset: false))
        if linked { try await link(persistence) }
        return persistence
    }

    private func link(_ persistence: PersistenceActor) async throws {
        let json = """
        {"id":"\(serverBookId)","rev":1,"title":"Linked","authors":[],
         "file":{"sha256":"\(sha)","size":4096,"fingerprint":"\(bookKey)"}}
        """
        let book = try JSONDecoder().decode(ShpindexLibraryBook.self, from: Data(json.utf8))
        try await persistence.linkShpindexLibraryBook(book, fingerprint: fingerprint, accountKey: "acct")
    }

    private func client(
        _ persistence: PersistenceActor, _ server: ShpindexAnnotationFakeServer, device: String = "device-a"
    ) -> ShpindexInkSyncClient {
        ShpindexInkSyncClient(
            baseURL: baseURL, bearerToken: "tok",
            transport: ShpindexAnnotationDeviceTransport(server: server, device: device), store: persistence
        )
    }

    private func epubLocator(quote: String = "nobody spoke of the war", href: String = "OEBPS/ch09.xhtml") -> Shpindle.Locator {
        Shpindle.Locator(
            bookFingerprint: fingerprint, href: href, progression: 0.42, totalProgression: 0.51,
            cfi: nil, page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: quote, textContextBefore: "the lamps were lit and ", textContextAfter: " again until spring."
        )
    }

    private var epubAnchor: AnnotationAnchor {
        .epub(href: "OEBPS/ch09.xhtml", cfi: "", serializedRange: EPUBSerializedRange(
            startContainerPath: "", startOffset: 0, endContainerPath: "", endOffset: 0
        ))
    }

    private func addHighlight(_ persistence: PersistenceActor, note: String? = nil) async throws -> HighlightRecord {
        try await persistence.addHighlight(
            locator: epubLocator(), anchor: epubAnchor, selectedText: "nobody spoke of the war",
            color: "yellow", note: note, toBookWithKey: bookKey
        )
    }

    private func pushedOps(_ server: ShpindexAnnotationFakeServer) async throws -> [[String: Any]] {
        try JSONSerialization.jsonObject(with: Data(try await server.opsJSON())) as? [[String: Any]] ?? []
    }

    // MARK: - Push

    @Test("Creating a highlight on a linked book pushes a spec-shaped highlight create")
    func highlightCreateIsPushed() async throws {
        let server = await makeServer()
        let device = try await makeDevice()
        let highlight = try await addHighlight(device, note: "Compare ch. 6")

        _ = try await client(device, server).syncAll()

        let op = try #require(try await pushedOps(server).first)
        #expect(op["action"] as? String == "upsert")
        #expect(op["id"] as? String == highlight.highlightId.uuidString.lowercased())
        #expect(op["book_id"] as? String == serverBookId)
        #expect((op["base_rev"] as? NSNumber)?.int64Value == 0)
        let fields = try #require(op["fields"] as? [String: Any])
        #expect(fields["kind"] as? String == "highlight")
        #expect(fields["color"] as? String == "yellow")
        #expect(fields["note"] as? String == "Compare ch. 6")
        #expect(fields["file_sha256"] as? String == sha)
        #expect(fields["client_created_at"] is String)
        #expect(Set(fields.keys).isSubset(of: [
            "kind", "locator", "color", "style", "note", "file_sha256", "client_data", "client_created_at",
        ]))
        // §6: Readium form, container-root href, text.highlight required.
        let locator = try #require(fields["locator"] as? [String: Any])
        #expect(locator["href"] as? String == "OEBPS/ch09.xhtml")
        let text = try #require(locator["text"] as? [String: Any])
        #expect(text["highlight"] as? String == "nobody spoke of the war")
        #expect(text["before"] as? String == "the lamps were lit and ")
        let locations = try #require(locator["locations"] as? [String: Any])
        #expect((locations["progression"] as? NSNumber)?.doubleValue == 0.42)

        let stored = try #require(await server.row(highlight.highlightId))
        #expect(stored.kind == "highlight")

        // Applied: the next sync sends nothing.
        await server.clearPushedOps()
        _ = try await client(device, server).syncAll()
        #expect(try await pushedOps(server).isEmpty)
    }

    @Test("Notes and bookmarks push with their own kinds and fields")
    func noteAndBookmarkArePushed() async throws {
        let server = await makeServer()
        let device = try await makeDevice()
        let note = try await device.addAnnotation(locator: epubLocator(), content: "A margin note", toBookWithKey: bookKey)
        let bookmark = try await device.addBookmark(locator: epubLocator(quote: "Chapter 9"), title: "Ch. 9", toBookWithKey: bookKey)

        _ = try await client(device, server).syncAll()

        let ops = try await pushedOps(server)
        let noteOp = try #require(ops.first { $0["id"] as? String == note.annotationId.uuidString.lowercased() })
        let noteFields = try #require(noteOp["fields"] as? [String: Any])
        #expect(noteFields["kind"] as? String == "note")
        #expect(noteFields["note"] as? String == "A margin note")
        #expect(noteFields["color"] == nil)

        let bookmarkOp = try #require(ops.first { $0["id"] as? String == bookmark.bookmarkId.uuidString.lowercased() })
        let bookmarkFields = try #require(bookmarkOp["fields"] as? [String: Any])
        #expect(bookmarkFields["kind"] as? String == "bookmark")
        #expect(bookmarkFields["title"] as? String == "Ch. 9")
        #expect(bookmarkFields["note"] == nil)
    }

    @Test("Editing colour, note and title pushes only the changed field; deleting sends a delete")
    func editsAndDeletesArePushed() async throws {
        let server = await makeServer()
        let device = try await makeDevice()
        let highlight = try await addHighlight(device)
        let bookmark = try await device.addBookmark(locator: epubLocator(quote: "Ch"), title: "Old", toBookWithKey: bookKey)
        let sync = client(device, server)
        _ = try await sync.syncAll()
        let createdRev = try #require(await server.row(highlight.highlightId)).rev
        await server.clearPushedOps()

        try await device.updateHighlightColor(highlightId: highlight.highlightId, color: "green")
        try await device.updateHighlightNote(highlightId: highlight.highlightId, note: "Later thought")
        try await device.updateBookmarkTitle(bookmarkId: bookmark.bookmarkId, title: "New")
        _ = try await sync.syncAll()

        let ops = try await pushedOps(server)
        let update = try #require(ops.first { $0["id"] as? String == highlight.highlightId.uuidString.lowercased() })
        #expect((update["base_rev"] as? NSNumber)?.int64Value == createdRev)
        #expect(update["book_id"] == nil)
        let fields = try #require(update["fields"] as? [String: Any])
        #expect(Set(fields.keys) == ["color", "note"])
        #expect(await server.row(highlight.highlightId)?.color == "green")
        #expect(await server.row(highlight.highlightId)?.note == "Later thought")
        #expect(await server.row(bookmark.bookmarkId)?.title == "New")

        await server.clearPushedOps()
        try await device.removeHighlight(highlightId: highlight.highlightId)
        _ = try await sync.syncAll()
        let delete = try #require(try await pushedOps(server).first)
        #expect(delete["action"] as? String == "delete")
        #expect(delete["fields"] == nil)
        #expect(await server.row(highlight.highlightId)?.deleted == true)
    }

    @Test("A highlight on an unlinked book waits, then pushes once the book is linked")
    func unlinkedBookWaitsForLink() async throws {
        let server = await makeServer()
        let device = try await makeDevice(linked: false)
        let highlight = try await addHighlight(device)
        // The server feed does not mention the book either, so nothing links it.
        let emptyServer = ShpindexAnnotationFakeServer()
        _ = try await client(device, emptyServer).syncAll()
        #expect(try await pushedOps(emptyServer).isEmpty)

        try await link(device)
        _ = try await client(device, server).syncAll()
        #expect(await server.row(highlight.highlightId)?.kind == "highlight")
    }

    @Test("A rejected op is dropped and never retried unchanged")
    func rejectedOpIsDropped() async throws {
        let server = await makeServer()
        let device = try await makeDevice()
        _ = try await addHighlight(device)
        await server.forceNextStatus("rejected")
        _ = try await client(device, server).syncAll()
        #expect(try await pushedOps(server).count == 1)
        _ = try await client(device, server).syncAll()
        #expect(try await pushedOps(server).count == 1)
    }

    @Test("An edit made while the create is still in flight reaches the server")
    func editDuringInflightCreateIsPushed() async throws {
        let server = await makeServer()
        let device = try await makeDevice()
        let highlight = try await addHighlight(device)
        let sync = client(device, server)
        // The create is sent but the server answers retry: it stays in flight.
        await server.forceNextStatus("retry")
        _ = try await sync.pushAnnotations()
        #expect(await server.row(highlight.highlightId) == nil)

        try await device.updateHighlightColor(highlightId: highlight.highlightId, color: "green")
        try await device.updateHighlightNote(highlightId: highlight.highlightId, note: "Added while sending")
        _ = try await sync.pushAnnotations()

        let stored = try #require(await server.row(highlight.highlightId))
        #expect(stored.color == "green")
        #expect(stored.note == "Added while sending")
        // The resent create kept its op id and frozen body (§16.2); the edit went in a second op.
        let ops = try await pushedOps(server)
        #expect(ops.count == 3)
        #expect(ops[0]["op_id"] as? String == ops[1]["op_id"] as? String)
        let edit = try #require(ops[2]["fields"] as? [String: Any])
        #expect(Set(edit.keys) == ["color", "note"])
    }

    @Test("A delete in flight keeps the annotation deleted when a pull arrives first")
    func inflightDeleteSurvivesPull() async throws {
        let server = await makeServer()
        let device = try await makeDevice()
        let highlight = try await addHighlight(device)
        let sync = client(device, server)
        _ = try await sync.syncAll()

        try await device.removeHighlight(highlightId: highlight.highlightId)
        await server.forceNextStatus("retry")
        _ = try await sync.pushAnnotations() // The delete is sent; the server answers retry.
        // Another device edits the highlight; this device pulls before the delete is decided.
        await server.serverEdit(id: highlight.highlightId.uuidString.lowercased(), field: "color", value: "blue")
        _ = try await sync.pullChanges()
        #expect(try await device.fetchHighlights(forBookWithKey: bookKey).isEmpty)

        _ = try await sync.pushAnnotations()
        #expect(await server.row(highlight.highlightId)?.deleted == true)
        _ = try await sync.syncAll()
        #expect(try await device.fetchHighlights(forBookWithKey: bookKey).isEmpty)
    }

    // MARK: - Pull

    private func pulledPage(rev: Int64 = 10, extra: String = "") -> String {
        """
        {"changes":[
          {"type":"book","id":"\(serverBookId)","rev":1,"deleted":false,
           "data":{"removed":false,"file":{"sha256":"\(sha)","fingerprint":"\(bookKey)"}}},
          {"type":"annotation","id":"3b2f6c8e-1111-4c2d-9e10-000000000001","rev":\(rev),"deleted":false,
           "data":{"book_id":"\(serverBookId)","kind":"highlight",
                   "locator":{"href":"OEBPS/ch09.xhtml","type":"application/xhtml+xml",
                              "locations":{"progression":0.42,"totalProgression":0.51},
                              "text":{"before":"lit and ","highlight":"nobody spoke","after":" again"}},
                   "color":"pink","style":null,"note":"From the web","title":null,
                   "strokes":null,"opacity":null,"width":null,"layout":null,
                   "file_sha256":"\(sha)","client_data":null,"created_device_id":"web",
                   "client_created_at":"2026-12-04T22:40:51Z","created_at":"2026-12-04T22:41:05Z",
                   "updated_at":"2026-12-04T22:41:05Z"}},
          {"type":"annotation","id":"3b2f6c8e-1111-4c2d-9e10-000000000002","rev":\(rev + 1),"deleted":false,
           "data":{"book_id":"\(serverBookId)","kind":"note",
                   "locator":{"href":"OEBPS/ch10.xhtml","locations":{"progression":0.1}},
                   "note":"Remote note","file_sha256":"\(sha)",
                   "client_created_at":"2026-12-04T22:40:52Z"}},
          {"type":"annotation","id":"3b2f6c8e-1111-4c2d-9e10-000000000003","rev":\(rev + 2),"deleted":false,
           "data":{"book_id":"\(serverBookId)","kind":"bookmark",
                   "locator":{"href":"OEBPS/ch11.xhtml","locations":{"progression":0}},
                   "title":"Remote bookmark","file_sha256":"\(sha)",
                   "client_created_at":"2026-12-04T22:40:53Z"}}\(extra)
        ],"cursor":"i:ep1:tenantA:\(rev + 2)","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":\(rev + 2)}
        """
    }

    private func scripted(_ pages: [String]) -> ScriptedPullTransport {
        ScriptedPullTransport(pages: pages)
    }

    @Test("Pulled highlights, notes and bookmarks land in the local stores with the server ids")
    func pulledRowsAreAdopted() async throws {
        let device = try await makeDevice()
        let transport = scripted([pulledPage()])
        let sync = ShpindexInkSyncClient(baseURL: baseURL, bearerToken: "tok", transport: transport, store: device)
        let summary = try await sync.pullChanges()

        #expect(summary.annotations.highlights == 1)
        #expect(summary.annotations.notes == 1)
        #expect(summary.annotations.bookmarks == 1)

        let highlights = try await device.fetchHighlights(forBookWithKey: bookKey)
        let highlight = try #require(highlights.first)
        #expect(highlights.count == 1)
        #expect(highlight.highlightId == UUID(uuidString: "3b2f6c8e-1111-4c2d-9e10-000000000001"))
        #expect(highlight.color == "pink")
        #expect(highlight.note == "From the web")
        #expect(highlight.selectedText == "nobody spoke")
        #expect(highlight.locator.href == "OEBPS/ch09.xhtml")
        #expect(highlight.locator.textQuote == "nobody spoke")
        #expect(highlight.locator.textContextBefore == "lit and ")
        // Renderable by the Readium adapter (needs a spine href + quote).
        #expect(ReadiumDecorationHighlightAdapter.spineHref(for: highlight) == "OEBPS/ch09.xhtml")

        let notes = try await device.fetchAnnotations(forBookWithKey: bookKey)
        #expect(notes.map(\.content) == ["Remote note"])
        let bookmarks = try await device.fetchBookmarks(forBookWithKey: bookKey)
        #expect(bookmarks.map(\.title) == ["Remote bookmark"])

        // Adopting pulled rows never echoes them back.
        _ = try await sync.syncAll()
        #expect(await transport.pushCount == 0)
    }

    @Test("Pulling the same rows again, or a full snapshot, never duplicates them")
    func repullIsIdempotent() async throws {
        let device = try await makeDevice()
        let transport = scripted([pulledPage(), pulledPage(), pulledPage(rev: 20)])
        let sync = ShpindexInkSyncClient(baseURL: baseURL, bearerToken: "tok", transport: transport, store: device)
        _ = try await sync.pullChanges()
        _ = try await sync.pullChanges()
        _ = try await sync.pullChanges()
        #expect(try await device.fetchHighlights(forBookWithKey: bookKey).count == 1)
        #expect(try await device.fetchAnnotations(forBookWithKey: bookKey).count == 1)
        #expect(try await device.fetchBookmarks(forBookWithKey: bookKey).count == 1)
    }

    @Test("A pulled tombstone deletes the local annotation")
    func pulledTombstoneDeletes() async throws {
        let device = try await makeDevice()
        let tombstone = """
        {"changes":[{"type":"annotation","id":"3b2f6c8e-1111-4c2d-9e10-000000000001","rev":30,"deleted":true,
          "data":{"book_id":"\(serverBookId)"}},
          {"type":"annotation","id":"3b2f6c8e-1111-4c2d-9e10-000000000003","rev":31,"deleted":true,
          "data":{"book_id":"\(serverBookId)"}}],
         "cursor":"i:ep1:tenantA:31","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":31}
        """
        let transport = scripted([pulledPage(), tombstone])
        let sync = ShpindexInkSyncClient(baseURL: baseURL, bearerToken: "tok", transport: transport, store: device)
        _ = try await sync.pullChanges()
        let summary = try await sync.pullChanges()
        #expect(summary.annotations.deleted == 2)
        #expect(try await device.fetchHighlights(forBookWithKey: bookKey).isEmpty)
        #expect(try await device.fetchBookmarks(forBookWithKey: bookKey).isEmpty)
        #expect(try await device.fetchAnnotations(forBookWithKey: bookKey).count == 1)
    }

    @Test("A pulled row arriving before its book is downloaded appears once the book is linked")
    func pulledRowWaitsForBook() async throws {
        let device = try PersistenceTestHelper.makePersistence()
        #expect(try await device.prepareInkSyncAccount("acct", reset: false))
        let transport = scripted([pulledPage()])
        let sync = ShpindexInkSyncClient(baseURL: baseURL, bearerToken: "tok", transport: transport, store: device)
        _ = try await sync.pullChanges()

        // Downloading the book links it and materializes the stored rows.
        _ = try await PersistenceTestHelper.insertBook(persistence: device, sha: sha, byteCount: 4096)
        #expect(try await device.fetchHighlights(forBookWithKey: bookKey).isEmpty)
        try await link(device)
        #expect(try await device.fetchHighlights(forBookWithKey: bookKey).count == 1)
        #expect(try await device.fetchBookmarks(forBookWithKey: bookKey).count == 1)
    }

    @Test("Removing a book from the device and downloading it again brings its synced annotations back")
    func redownloadRestoresAnnotations() async throws {
        let server = await makeServer()
        let device = try await makeDevice()
        let highlight = try await addHighlight(device)
        try await device.updateHighlightColor(highlightId: highlight.highlightId, color: "green")
        let bookmark = try await device.addBookmark(locator: epubLocator(quote: "B"), title: "Kept", toBookWithKey: bookKey)
        let sync = client(device, server)
        _ = try await sync.syncAll()

        try await device.deleteBook(fingerprintKey: bookKey)
        #expect(try await device.fetchHighlights(forBookWithKey: bookKey).isEmpty)
        _ = try await sync.syncAll()
        // Removing the book is not a delete: the server keeps the annotations.
        #expect(await server.row(highlight.highlightId)?.deleted == false)

        _ = try await PersistenceTestHelper.insertBook(persistence: device, sha: sha, byteCount: 4096)
        try await link(device)
        let restored = try await device.fetchHighlights(forBookWithKey: bookKey)
        #expect(restored.map(\.highlightId) == [highlight.highlightId])
        #expect(restored.first?.color == "green")
        #expect(try await device.fetchBookmarks(forBookWithKey: bookKey).map(\.bookmarkId) == [bookmark.bookmarkId])
    }

    // MARK: - Conflicts

    @Test("A conflict adopts the server value for the conflicting field")
    func conflictAdoptsServerField() async throws {
        let server = await makeServer()
        let device = try await makeDevice()
        let highlight = try await addHighlight(device)
        let sync = client(device, server)
        _ = try await sync.syncAll()

        // Another device changes the colour; this device changes it too, before pulling.
        await server.serverEdit(id: highlight.highlightId.uuidString.lowercased(), field: "color", value: "pink")
        try await device.updateHighlightColor(highlightId: highlight.highlightId, color: "green")
        _ = try await sync.pushAnnotations()

        let local = try #require(try await device.fetchHighlights(forBookWithKey: bookKey).first)
        #expect(local.color == "pink")
        #expect(await server.row(highlight.highlightId)?.color == "pink")
    }

    @Test("Concurrent note edits merge without losing text")
    func concurrentNotesMerge() async throws {
        let server = await makeServer()
        let device = try await makeDevice()
        let highlight = try await addHighlight(device, note: "Mine")
        let sync = client(device, server)
        _ = try await sync.syncAll()

        await server.serverEdit(id: highlight.highlightId.uuidString.lowercased(), field: "note", value: "Theirs")
        try await device.updateHighlightNote(highlightId: highlight.highlightId, note: "Mine, revised")
        _ = try await sync.pushAnnotations()

        let local = try #require(try await device.fetchHighlights(forBookWithKey: bookKey).first)
        #expect(local.note == "Theirs\n\nMine, revised")
    }

    @Test("A pulled row does not overwrite a field with a pending local edit")
    func pendingLocalEditWins() async throws {
        let device = try await makeDevice()
        let transport = scripted([pulledPage(), pulledPage(rev: 20)])
        let sync = ShpindexInkSyncClient(baseURL: baseURL, bearerToken: "tok", transport: transport, store: device)
        _ = try await sync.pullChanges()
        let id = try #require(UUID(uuidString: "3b2f6c8e-1111-4c2d-9e10-000000000001"))
        try await device.updateHighlightColor(highlightId: id, color: "green")

        _ = try await sync.pullChanges()
        let local = try #require(try await device.fetchHighlights(forBookWithKey: bookKey).first)
        #expect(local.color == "green")
        #expect(local.note == "From the web")
    }

    @Test("Deleting locally wins over a pulled update; an update to a server tombstone is gone")
    func deleteWinsAndGone() async throws {
        let server = await makeServer()
        let device = try await makeDevice()
        let kept = try await addHighlight(device)
        let bookmark = try await device.addBookmark(locator: epubLocator(quote: "B"), title: "B", toBookWithKey: bookKey)
        let sync = client(device, server)
        _ = try await sync.syncAll()

        // Server deletes the bookmark while this device renames it.
        await server.serverDelete(id: bookmark.bookmarkId.uuidString.lowercased())
        try await device.updateBookmarkTitle(bookmarkId: bookmark.bookmarkId, title: "Renamed")
        _ = try await sync.pushAnnotations()
        #expect(try await device.fetchBookmarks(forBookWithKey: bookKey).isEmpty)

        // This device deletes the highlight while the server edits it: the delete wins.
        await server.serverEdit(id: kept.highlightId.uuidString.lowercased(), field: "color", value: "blue")
        try await device.removeHighlight(highlightId: kept.highlightId)
        _ = try await sync.syncAll()
        #expect(try await device.fetchHighlights(forBookWithKey: bookKey).isEmpty)
        #expect(await server.row(kept.highlightId)?.deleted == true)
    }

    // MARK: - Backfill

    /// Inserts a highlight the way a build before task 0095 stored it: no sync state.
    private func insertLegacyHighlight(_ container: ModelContainer, quote: String) throws -> UUID {
        let context = ModelContext(container)
        let key = bookKey
        let book = try #require(try context.fetch(FetchDescriptor<Book>(predicate: #Predicate { $0.fingerprintKey == key })).first)
        let highlight = Highlight(locator: epubLocator(quote: quote), selectedText: quote, color: "yellow")
        highlight.book = book
        context.insert(highlight)
        let bookmark = Bookmark(locator: epubLocator(quote: quote + "!"), title: "Legacy")
        bookmark.book = book
        context.insert(bookmark)
        try context.save()
        return highlight.highlightId
    }

    @Test("Existing local annotations are backfilled once per account, then never re-sent")
    func backfillRunsOnce() async throws {
        let server = await makeServer()
        let container = try PersistenceTestHelper.makeContainer()
        let device = try await makeDevice(container: container)
        let legacy = try insertLegacyHighlight(container, quote: "old passage")

        let sync = client(device, server)
        let first = try await sync.pushAnnotations()
        #expect(first.backfilled == 2)
        #expect(await server.row(legacy)?.kind == "highlight")
        #expect(await server.liveRowCount == 2)

        // A later sync sends nothing more, and a second legacy row is not swept again.
        await server.clearPushedOps()
        _ = try insertLegacyHighlight(container, quote: "another")
        let second = try await sync.pushAnnotations()
        #expect(second.backfilled == nil)
        #expect(try await pushedOps(server).isEmpty)
    }

    @Test("Signing into a new account after a reset backfills again for that account")
    func backfillRunsPerAccount() async throws {
        let server = await makeServer()
        let container = try PersistenceTestHelper.makeContainer()
        let device = try await makeDevice(container: container)
        _ = try insertLegacyHighlight(container, quote: "old passage")
        _ = try await client(device, server).pushAnnotations()

        #expect(try await device.prepareInkSyncAccount("acct-2", reset: true))
        let other = await makeServer()
        let summary = try await client(device, other).syncAll()
        _ = summary
        #expect(await other.liveRowCount == 2)
    }

    // MARK: - Two devices

    @Test("A highlight, note and bookmark made on device A appear on device B, and deletes propagate")
    func twoDeviceRoundTrip() async throws {
        let server = await makeServer()
        let deviceA = try await makeDevice()
        let deviceB = try await makeDevice()
        let syncA = client(deviceA, server, device: "device-a")
        let syncB = client(deviceB, server, device: "device-b")

        let highlight = try await addHighlight(deviceA, note: "Note on A")
        let note = try await deviceA.addAnnotation(locator: epubLocator(), content: "Standalone", toBookWithKey: bookKey)
        let bookmark = try await deviceA.addBookmark(locator: epubLocator(quote: "x"), title: "Mark", toBookWithKey: bookKey)
        _ = try await syncA.syncAll()
        _ = try await syncB.syncAll()

        let onB = try await deviceB.fetchHighlights(forBookWithKey: bookKey)
        #expect(onB.map(\.highlightId) == [highlight.highlightId])
        #expect(onB.first?.note == "Note on A")
        #expect(onB.first?.anchor == epubAnchor)
        #expect(try await deviceB.fetchAnnotations(forBookWithKey: bookKey).map(\.annotationId) == [note.annotationId])
        #expect(try await deviceB.fetchBookmarks(forBookWithKey: bookKey).map(\.bookmarkId) == [bookmark.bookmarkId])

        // B edits the colour; A sees it. A deletes the note and bookmark; B loses them.
        try await deviceB.updateHighlightColor(highlightId: highlight.highlightId, color: "blue")
        _ = try await syncB.syncAll()
        try await deviceA.removeAnnotation(annotationId: note.annotationId)
        try await deviceA.removeBookmark(bookmarkId: bookmark.bookmarkId)
        _ = try await syncA.syncAll()
        _ = try await syncB.syncAll()

        #expect(try await deviceA.fetchHighlights(forBookWithKey: bookKey).first?.color == "blue")
        #expect(try await deviceB.fetchAnnotations(forBookWithKey: bookKey).isEmpty)
        #expect(try await deviceB.fetchBookmarks(forBookWithKey: bookKey).isEmpty)
        #expect(try await deviceB.fetchHighlights(forBookWithKey: bookKey).count == 1)

        // A fresh install of B pulls everything again without duplicates.
        let freshB = try await makeDevice()
        _ = try await client(freshB, server, device: "device-b2").syncAll()
        _ = try await client(freshB, server, device: "device-b2").syncAll()
        #expect(try await freshB.fetchHighlights(forBookWithKey: bookKey).count == 1)
        #expect(try await freshB.fetchAnnotations(forBookWithKey: bookKey).isEmpty)
        // Pulled rows are tracked, so B's own backfill does not re-push them as new.
        #expect(await server.liveRowCount == 1)
    }

    @Test("Task 0182: a bookmark from the reader button reaches device B with its place, and B finds its chapter")
    func readerButtonBookmarkRoundTrip() async throws {
        let server = await makeServer()
        let deviceA = try await makeDevice()
        let deviceB = try await makeDevice()
        // As ReadiumEPUBHost saves it: OPF-relative chapter, progressions, the
        // page's first words and the text before them; titled with the chapter.
        let saved = Shpindle.Locator(
            bookFingerprint: fingerprint, href: "ch09.xhtml", progression: 0.42, totalProgression: 0.51,
            cfi: nil, page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: "nobody spoke of the war", textContextBefore: "the lamps were lit and ",
            textContextAfter: nil)
        let bookmark = try await deviceA.addBookmark(locator: saved, title: "Chapter Nine", toBookWithKey: bookKey)
        _ = try await client(deviceA, server, device: "device-a").syncAll()
        _ = try await client(deviceB, server, device: "device-b").syncAll()

        let onB = try #require(try await deviceB.fetchBookmarks(forBookWithKey: bookKey).first)
        #expect(onB.bookmarkId == bookmark.bookmarkId)
        #expect(onB.title == "Chapter Nine")
        #expect(onB.locator.textQuote == "nobody spoke of the war")
        #expect(onB.locator.textContextBefore == "the lamps were lit and ")
        #expect(onB.locator.progression == 0.42)
        #expect(onB.locator.totalProgression == 0.51)
        // B's reader matches it to the chapter on screen (Readium's reading order).
        let readingOrder = ["OEBPS/ch08.xhtml", "OEBPS/ch09.xhtml"]
        #expect(ReaderBookmarkVisibility.inChapter(
            [onB], currentHref: "OEBPS/ch09.xhtml", readingOrder: readingOrder).count == 1)
        #expect(ReaderBookmarkVisibility.inChapter(
            [onB], currentHref: "OEBPS/ch08.xhtml", readingOrder: readingOrder).isEmpty)
    }

    @Test("Task 0182: a PDF bookmark round-trips its page")
    func pdfBookmarkLocatorRoundTrip() throws {
        let pdf = DocumentFingerprint(contentSHA256: sha, fileByteCount: 10, format: .pdf)
        let locator = try #require(LocatorFactory.pdf(fingerprint: pdf, page: 41, totalProgression: 0.34))
        let wire = try #require(ShpindexAnnotationLocator.encode(locator, quote: nil))
        let decoded = try #require(ShpindexAnnotationLocator.decode(wire, fingerprint: pdf))
        #expect(decoded.page == 41)
    }

    // MARK: - Locators

    @Test("A PDF highlight pushes the closest spec form and round-trips its page")
    func pdfLocatorRoundTrip() throws {
        let pdf = DocumentFingerprint(contentSHA256: sha, fileByteCount: 10, format: .pdf)
        let locator = Shpindle.Locator(
            bookFingerprint: pdf, href: nil, progression: nil, totalProgression: 0.25, cfi: nil, page: 11,
            charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil
        )
        let wire = try #require(ShpindexAnnotationLocator.encode(locator, quote: "PDF words"))
        let object = try #require(try JSONSerialization.jsonObject(with: wire) as? [String: Any])
        #expect(object["href"] as? String == ShpindexAnnotationLocator.pdfHref)
        #expect(object["type"] as? String == "application/pdf")
        let locations = try #require(object["locations"] as? [String: Any])
        #expect((locations["position"] as? NSNumber)?.intValue == 12)
        #expect((object["text"] as? [String: Any])?["highlight"] as? String == "PDF words")

        let decoded = try #require(ShpindexAnnotationLocator.decode(wire, fingerprint: pdf))
        #expect(decoded.page == 11)
        #expect(decoded.totalProgression == 0.25)
    }

    @Test("A pulled locator with an unsafe href is not decoded")
    func unsafePulledHrefIsRefused() throws {
        for href in ["../secret.xhtml", "OEBPS/../../x.xhtml", "https://evil.test/a", "a\\b.xhtml", ""] {
            let data = try JSONSerialization.data(withJSONObject: ["href": href, "text": ["highlight": "x"]])
            #expect(ShpindexAnnotationLocator.decode(data, fingerprint: fingerprint) == nil, "\(href)")
        }
        let ok = try JSONSerialization.data(withJSONObject: ["href": "/OEBPS/ch1.xhtml", "text": ["highlight": "x"]])
        #expect(ShpindexAnnotationLocator.decode(ok, fingerprint: fingerprint)?.href == "OEBPS/ch1.xhtml")
    }

    @Test("Locator encoding strips a leading slash and bounds text fields to 4 KiB")
    func locatorIsBounded() throws {
        let long = String(repeating: "é", count: 5000)
        let wire = try #require(ShpindexAnnotationLocator.encode(epubLocator(quote: long, href: "/OEBPS/ch1.xhtml"), quote: long))
        let object = try #require(try JSONSerialization.jsonObject(with: wire) as? [String: Any])
        #expect(object["href"] as? String == "OEBPS/ch1.xhtml")
        let text = try #require(object["text"] as? [String: Any])
        let highlight = try #require(text["highlight"] as? String)
        #expect(highlight.utf8.count <= 4096)
        #expect(!highlight.isEmpty)
        #expect(wire.count <= 16 * 1024)
    }
}

/// Serves scripted own-feed pages in order; push and team requests succeed and are counted.
actor ScriptedPullTransport: ShpindexHTTPTransport {
    private var pages: [String]
    private(set) var pushCount = 0

    init(pages: [String]) { self.pages = pages }

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        switch request.url.path {
        case "/v1/sync/changes":
            let body = pages.isEmpty
                ? #"{"changes":[],"cursor":"i:ep1:tenantA:99","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":99}"#
                : pages.removeFirst()
            return ShpindexHTTPResponse(statusCode: 200, body: Data(body.utf8))
        case "/v1/team/changes":
            return ShpindexHTTPResponse(statusCode: 200, body: Data(#"{"changes":[],"cursor":"ti:1","has_more":false,"head_rev":0}"#.utf8))
        default:
            pushCount += 1
            return ShpindexHTTPResponse(statusCode: 200, body: Data(#"{"results":[],"head_rev":0}"#.utf8))
        }
    }
}
