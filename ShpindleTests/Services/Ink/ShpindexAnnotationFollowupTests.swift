// Purpose: Follow-ups from the #105 review (task 0098): constant fetch counts per
// batch, predicate fetches for push, container-relative hrefs, empty highlight text,
// gone-on-create logging, pruned sweep safety, delete answered by merged, note size.

import Foundation
import SwiftData
import Testing
@testable import Shpindle

@Suite("Shpindex annotation sync follow-ups (task 0098)")
struct ShpindexAnnotationFollowupTests {

    private let baseURL = URL(string: "https://sync.example.test")!
    private let serverBookId = "6f1c2a8e-0b7d-4f43-9a51-3c0de2b1a777"
    private let sha = String(repeating: "d", count: 64)
    private var fingerprint: DocumentFingerprint {
        DocumentFingerprint(contentSHA256: sha, fileByteCount: 4096, format: .epub)
    }
    private var bookKey: String { fingerprint.canonicalKey }

    // MARK: - Fixtures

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

    private func client(_ p: PersistenceActor, _ server: ShpindexAnnotationFakeServer) -> ShpindexInkSyncClient {
        ShpindexInkSyncClient(
            baseURL: baseURL, bearerToken: "tok",
            transport: ShpindexAnnotationDeviceTransport(server: server, device: "device-a"), store: p
        )
    }

    private func makeServer() async -> ShpindexAnnotationFakeServer {
        let server = ShpindexAnnotationFakeServer()
        await server.addBook(id: serverBookId, sha: sha, fingerprint: bookKey)
        return server
    }

    private func locator(quote: String? = "nobody spoke") -> Shpindle.Locator {
        Shpindle.Locator(
            bookFingerprint: fingerprint, href: "OEBPS/ch09.xhtml", progression: 0.4, totalProgression: 0.5,
            cfi: nil, page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: quote, textContextBefore: nil, textContextAfter: nil
        )
    }

    private var anchor: AnnotationAnchor {
        .epub(href: "OEBPS/ch09.xhtml", cfi: "", serializedRange: EPUBSerializedRange(
            startContainerPath: "", startOffset: 0, endContainerPath: "", endOffset: 0
        ))
    }

    private func addHighlight(_ p: PersistenceActor, note: String? = nil) async throws -> HighlightRecord {
        try await p.addHighlight(
            locator: locator(), anchor: anchor, selectedText: "nobody spoke",
            color: "yellow", note: note, toBookWithKey: bookKey
        )
    }

    private func bookmarkRow(_ n: Int) -> ShpindexPulledAnnotation {
        let id = UUID()
        let payload = """
        {"book_id":"\(serverBookId)","kind":"bookmark",
         "locator":{"href":"OEBPS/ch\(n).xhtml","locations":{"progression":0}},
         "title":"B\(n)","file_sha256":"\(sha)","client_created_at":"2026-12-04T22:40:53Z"}
        """
        return ShpindexPulledAnnotation(
            id: id, rev: Int64(10 + n), deleted: false, bookId: serverBookId, kind: .bookmark,
            payload: Data(payload.utf8)
        )
    }

    private func highlightPage(id: UUID, rev: Int64, note: String) -> String {
        """
        {"changes":[
          {"type":"book","id":"\(serverBookId)","rev":1,"deleted":false,
           "data":{"removed":false,"file":{"sha256":"\(sha)","fingerprint":"\(bookKey)"}}},
          {"type":"annotation","id":"\(id.uuidString.lowercased())","rev":\(rev),"deleted":false,
           "data":{"book_id":"\(serverBookId)","kind":"highlight",
                   "locator":{"href":"OEBPS/ch09.xhtml","locations":{"progression":0.42},
                              "text":{"highlight":"nobody spoke"}},
                   "color":"pink","note":\(String(data: (try? JSONEncoder().encode(note)) ?? Data("\"\"".utf8), encoding: .utf8) ?? "\"\""),
                   "file_sha256":"\(sha)","client_created_at":"2026-12-04T22:40:51Z"}}
        ],"cursor":"i:ep1:tenantA:\(rev)","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":\(rev)}
        """
    }

    // MARK: - Items 1 and 2: fetch counts

    @Test("Applying a pulled batch issues a constant number of fetches, not one per row")
    func pullFetchCountIsConstant() async throws {
        let small = try await makeDevice()
        let big = try await makeDevice()
        let smallFetches = try await small.countedFetchesApplyingPulledAnnotations(
            (0..<5).map(bookmarkRow), snapshot: true
        )
        let bigFetches = try await big.countedFetchesApplyingPulledAnnotations(
            (0..<300).map(bookmarkRow), snapshot: true
        )
        #expect(smallFetches == bigFetches)
        #expect(bigFetches < 20)
        #expect(try await big.fetchBookmarks(forBookWithKey: bookKey).count == 300)
    }

    @Test("Push rounds fetch only states with something to push")
    func pendingStatesPredicate() throws {
        let container = try ModelContainer(
            for: Schema(SchemaV16.models),
            configurations: [ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true)]
        )
        let context = ModelContext(container)
        func state(_ configure: (ShpindexAnnotationState) -> Void = { _ in }) -> UUID {
            let id = UUID()
            let row = ShpindexAnnotationState(annotationId: id, kind: "highlight", bookFingerprintKey: bookKey, fileSha256: sha)
            row.serverRev = 5
            configure(row)
            context.insert(row)
            return id
        }
        for _ in 0..<50 { _ = state() } // settled: nothing to push
        let dirty = state { $0.dirtyFields = "color" }
        let deleting = state { $0.pendingDelete = true }
        let inflight = state { $0.inflightOpId = UUID() }
        try context.save()

        let pending = try ModelContext(container).fetch(PersistenceActor.pendingStatesDescriptor())
        #expect(Set(pending.map(\.annotationId)) == [dirty, deleting, inflight])
        let sorted = try ModelContext(container).fetch(PersistenceActor.pendingStatesDescriptor(sorted: true))
        #expect(sorted.count == 3)
    }

    // MARK: - Item 3: hrefs

    @Test("Legacy OPF-relative hrefs become container-root-relative; others are untouched")
    func containerRelativeHrefs() {
        let f = { ShpindexAnnotationLocator.containerRelativeHref($0, opfDirectory: $1) }
        #expect(f("ch1.xhtml", "OEBPS") == "OEBPS/ch1.xhtml")
        #expect(f("../Text/ch1.xhtml", "OEBPS/Content") == "OEBPS/Text/ch1.xhtml")
        #expect(f("OEBPS/ch1.xhtml", "OEBPS") == "OEBPS/ch1.xhtml")
        #expect(f("ch1.xhtml", "") == "ch1.xhtml")
        #expect(f("ch1.xhtml", nil) == "ch1.xhtml")
        #expect(f("../../x.xhtml", "OEBPS") == "../../x.xhtml")
    }

    @Test("The OPF directory comes from container.xml")
    func opfDirectoryFromContainer() {
        func xml(_ path: String) -> Data {
            Data("""
            <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
            <rootfiles><rootfile full-path="\(path)" media-type="application/oebps-package+xml"/></rootfiles></container>
            """.utf8)
        }
        #expect(ShpindexAnnotationLocator.opfDirectory(containerXML: xml("OEBPS/content.opf")) == "OEBPS")
        #expect(ShpindexAnnotationLocator.opfDirectory(containerXML: xml("content.opf")) == "")
        #expect(ShpindexAnnotationLocator.opfDirectory(containerXML: Data("nope".utf8)) == nil)
    }

    @Test("Encoding applies the OPF directory; pulled hrefs are kept as the container-relative form")
    func encodeAndDecodeHref() throws {
        let legacy = locator()
        var legacyLoc = legacy
        legacyLoc = Shpindle.Locator(
            bookFingerprint: fingerprint, href: "ch1.xhtml", progression: 0.1, totalProgression: 0.1,
            cfi: nil, page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: "q", textContextBefore: nil, textContextAfter: nil
        )
        let wire = try #require(ShpindexAnnotationLocator.encode(legacyLoc, quote: "q", opfDirectory: "OEBPS"))
        let object = try #require(try JSONSerialization.jsonObject(with: wire) as? [String: Any])
        #expect(object["href"] as? String == "OEBPS/ch1.xhtml")
        let back = try #require(ShpindexAnnotationLocator.decode(wire, fingerprint: fingerprint))
        #expect(back.href == "OEBPS/ch1.xhtml")
    }

    // MARK: - Item 4: empty highlight text

    @Test("An empty quote is omitted from the pushed locator instead of sent as an empty string")
    func emptyHighlightTextIsOmitted() throws {
        let wire = try #require(ShpindexAnnotationLocator.encode(locator(quote: ""), quote: ""))
        let object = try #require(try JSONSerialization.jsonObject(with: wire) as? [String: Any])
        let text = object["text"] as? [String: Any]
        #expect(text?["highlight"] == nil)
        #expect(ShpindexAnnotationLocator.highlightText(selectedText: "", locator: locator(quote: ""), anchor: nil) == nil)
        #expect(ShpindexAnnotationLocator.highlightText(selectedText: "", locator: locator(quote: "from quote"), anchor: nil) == "from quote")
        #expect(ShpindexAnnotationLocator.highlightText(selectedText: "sel", locator: locator(quote: "q"), anchor: nil) == "sel")
    }

    // MARK: - Item 5: gone on create

    @Test("gone on a create names the kind and id, and still deletes the local row")
    func goneOnCreate() async throws {
        let id = UUID()
        let message = PersistenceActor.goneOnCreateMessage(kind: "highlight", id: id)
        #expect(message.contains("highlight"))
        #expect(message.contains(id.uuidString.lowercased()))

        let server = await makeServer()
        let device = try await makeDevice()
        _ = try await addHighlight(device)
        await server.forceNextStatus("gone")
        _ = try await client(device, server).syncAll()
        #expect(try await device.fetchHighlights(forBookWithKey: bookKey).isEmpty)
    }

    // MARK: - Item 6: pruned sweep safety

    @Test("A pruned snapshot never deletes a synced row only because its server copy failed to parse")
    func prunedSweepKeepsUnparsedRows() async throws {
        let device = try await makeDevice()
        let id = UUID()
        let sync = ShpindexInkSyncClient(
            baseURL: baseURL, bearerToken: "tok",
            transport: ScriptedPullTransport(pages: [highlightPage(id: id, rev: 10, note: "n")]), store: device
        )
        _ = try await sync.pullChanges()
        #expect(try await device.fetchHighlights(forBookWithKey: bookKey).count == 1)

        func batch(unparsed: Set<UUID>) -> InkPullChangeBatch {
            InkPullChangeBatch(
                books: [], inkUpserts: [], annotationTombstones: [], cursor: "i:ep1:tenantA:20",
                epoch: "ep1", tenantId: "tenantA", headRev: 20, unparsedAnnotationIds: unparsed
            )
        }
        try await device.applyPrunedSnapshotResync(batch(unparsed: [id]))
        #expect(try await device.fetchHighlights(forBookWithKey: bookKey).count == 1)

        // Control: genuinely absent from the snapshot, it is swept.
        try await device.applyPrunedSnapshotResync(batch(unparsed: []))
        #expect(try await device.fetchHighlights(forBookWithKey: bookKey).isEmpty)
    }

    // MARK: - Item 7: delete answered by merged

    @Test("A delete answered merged applies the server row first and cannot resurrect the row")
    func deleteAnsweredByMerged() async throws {
        let device = try await makeDevice()
        let id = UUID()
        let sync = ShpindexInkSyncClient(
            baseURL: baseURL, bearerToken: "tok",
            transport: ScriptedPullTransport(pages: [highlightPage(id: id, rev: 10, note: "n")]), store: device
        )
        _ = try await sync.pullChanges()
        try await device.removeHighlight(highlightId: id)
        let ops = try await device.claimAnnotationOpsForPush(excluding: [], maxCount: 10, maxBytes: 1 << 20)
        let op = try #require(ops.first { $0.annotationId == id })
        #expect(op.isDelete)

        let entity = ShpindexPulledAnnotation(
            id: id, rev: 11, deleted: false, bookId: serverBookId, kind: .highlight,
            payload: Data("""
            {"book_id":"\(serverBookId)","kind":"highlight",
             "locator":{"href":"OEBPS/ch09.xhtml","text":{"highlight":"nobody spoke"}},
             "color":"green","file_sha256":"\(sha)","client_created_at":"2026-12-04T22:40:51Z"}
            """.utf8)
        )
        try await device.applyAnnotationPushOutcomes([
            ShpindexAnnotationPushOutcome(
                opId: op.opId, annotationId: id, status: "merged", rev: 11, bookId: serverBookId, entity: entity
            )
        ])
        #expect(try await device.fetchHighlights(forBookWithKey: bookKey).isEmpty)
        // The delete is still owed to the server.
        let again = try await device.claimAnnotationOpsForPush(excluding: [], maxCount: 10, maxBytes: 1 << 20)
        #expect(again.contains { $0.annotationId == id && $0.isDelete })
    }

    // MARK: - Item 8: note size

    // Task 0100: merged notes up to 128 KiB (§8) are applied; boundaries are in
    // ShpindexAnnotationPushReentrancyTests.
    @Test("A merged note over 128 KiB is not truncated: the local note is kept")
    func oversizedNoteKeepsLocal() async throws {
        let device = try await makeDevice()
        let id = UUID()
        let huge = String(repeating: "a", count: 129 * 1024)
        let sync = ShpindexInkSyncClient(
            baseURL: baseURL, bearerToken: "tok",
            transport: ScriptedPullTransport(pages: [
                highlightPage(id: id, rev: 10, note: "small"), highlightPage(id: id, rev: 11, note: huge),
            ]), store: device
        )
        _ = try await sync.pullChanges()
        _ = try await sync.pullChanges()
        let highlight = try #require(try await device.fetchHighlights(forBookWithKey: bookKey).first)
        #expect(highlight.note == "small")
    }
}
