// Purpose: Review follow-ups from #107 (task 0100): a push claim that suspends on the
// EPUB container read cannot drop a concurrent local edit or resurrect a create
// deleted meanwhile; merged notes up to 128 KiB are applied; a delete answered with
// a server tombstone is not re-queued; batch lookups past one chunk; hrefs already
// container-relative outside the OPF directory are kept.

import Foundation
import SwiftData
import Testing
@testable import Shpindle

/// Holds a claim inside its container read until the test releases it.
private final class ContainerReadGate: Sendable {
    private let entered: AsyncStream<String>
    private let enteredContinuation: AsyncStream<String>.Continuation
    private let release: AsyncStream<Void>
    private let releaseContinuation: AsyncStream<Void>.Continuation
    let info: ShpindexEPUBContainerInfo

    init(info: ShpindexEPUBContainerInfo) {
        (entered, enteredContinuation) = AsyncStream<String>.makeStream()
        (release, releaseContinuation) = AsyncStream<Void>.makeStream()
        self.info = info
    }

    var reader: @Sendable (String) async -> ShpindexEPUBContainerInfo? {
        { [self] key in
            enteredContinuation.yield(key)
            for await _ in release { break }
            return info
        }
    }

    /// Waits until a claim is suspended in the read.
    func waitUntilEntered() async {
        for await _ in entered { return }
    }

    func open() { releaseContinuation.finish() }
}

@Suite("Shpindex annotation push reentrancy and note size (task 0100)")
struct ShpindexAnnotationPushReentrancyTests {

    private let baseURL = URL(string: "https://sync.example.test")!
    private let serverBookId = "6f1c2a8e-0b7d-4f43-9a51-3c0de2b1a777"
    private let sha = String(repeating: "e", count: 64)
    private var fingerprint: DocumentFingerprint {
        DocumentFingerprint(contentSHA256: sha, fileByteCount: 4096, format: .epub)
    }
    private var bookKey: String { fingerprint.canonicalKey }
    private let instant: @Sendable (String) async -> ShpindexEPUBContainerInfo? = { _ in
        ShpindexEPUBContainerInfo(opfDirectory: "OEBPS")
    }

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

    private func addHighlight(_ p: PersistenceActor, href: String = "OEBPS/ch09.xhtml") async throws -> UUID {
        let locator = Shpindle.Locator(
            bookFingerprint: fingerprint, href: href, progression: 0.4, totalProgression: 0.5,
            cfi: nil, page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: "nobody spoke", textContextBefore: nil, textContextAfter: nil
        )
        let anchor = AnnotationAnchor.epub(href: href, cfi: "", serializedRange: EPUBSerializedRange(
            startContainerPath: "", startOffset: 0, endContainerPath: "", endOffset: 0
        ))
        return try await p.addHighlight(
            locator: locator, anchor: anchor, selectedText: "nobody spoke",
            color: "yellow", note: nil, toBookWithKey: bookKey
        ).highlightId
    }

    private func jsonString(_ value: String) -> String {
        String(data: (try? JSONEncoder().encode(value)) ?? Data("\"\"".utf8), encoding: .utf8) ?? "\"\""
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
                   "color":"pink","note":\(jsonString(note)),
                   "file_sha256":"\(sha)","client_created_at":"2026-12-04T22:40:51Z"}}
        ],"cursor":"i:ep1:tenantA:\(rev)","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":\(rev)}
        """
    }

    /// A highlight the server already has (rev 10), so edits push as field updates.
    private func pullSyncedHighlight(_ p: PersistenceActor, id: UUID, note: String = "n") async throws {
        let sync = ShpindexInkSyncClient(
            baseURL: baseURL, bearerToken: "tok",
            transport: ScriptedPullTransport(pages: [highlightPage(id: id, rev: 10, note: note)]), store: p
        )
        _ = try await sync.pullChanges()
    }

    private func claim(_ p: PersistenceActor) async throws -> [ShpindexAnnotationPushRecord] {
        try await p.claimAnnotationOpsForPush(excluding: [], maxCount: 50, maxBytes: 1 << 20, readContainer: instant)
    }

    private func applied(_ records: [ShpindexAnnotationPushRecord], rev: Int64) -> [ShpindexAnnotationPushOutcome] {
        records.map {
            ShpindexAnnotationPushOutcome(
                opId: $0.opId, annotationId: $0.annotationId, status: "applied", rev: rev,
                bookId: serverBookId, entity: nil
            )
        }
    }

    private func object(_ body: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    // MARK: - Scope 1: reentrancy

    @Test("A local edit and a create→delete made while a claim waits on the EPUB read are neither lost nor resurrected")
    func claimSuspendedOnContainerRead() async throws {
        let device = try await makeDevice()
        let edited = UUID()
        try await pullSyncedHighlight(device, id: edited)
        try await device.updateHighlightColor(highlightId: edited, color: "green")
        // Queued first, so a claim that read its row before suspending would push it.
        let doomed = try await addHighlight(device)
        let created = try await addHighlight(device, href: "ch09.xhtml") // legacy OPF-relative href

        let gate = ContainerReadGate(info: ShpindexEPUBContainerInfo(opfDirectory: "OEBPS"))
        let claiming = Task {
            try await device.claimAnnotationOpsForPush(
                excluding: [], maxCount: 50, maxBytes: 1 << 20, readContainer: gate.reader
            )
        }
        await gate.waitUntilEntered()
        // The actor is free while the claim awaits: these land in the middle of it.
        try await device.updateHighlightNote(highlightId: edited, note: "edited during claim")
        try await device.removeHighlight(highlightId: doomed)
        gate.open()
        let first = try await claiming.value

        #expect(!first.contains { $0.annotationId == doomed })
        let create = try #require(first.first { $0.annotationId == created })
        let fields = try #require(try object(create.body)["fields"] as? [String: Any])
        let locator = try #require(fields["locator"] as? [String: Any])
        #expect(locator["href"] as? String == "OEBPS/ch09.xhtml")

        // Whatever this claim did not carry is still queued for the next one.
        try await device.applyAnnotationPushOutcomes(applied(first, rev: 11))
        let second = try await claim(device)
        #expect(!second.contains { $0.annotationId == doomed })
        let editBodies = (first + second).filter { $0.annotationId == edited }.map { try? object($0.body) }
        let pushedFields = editBodies.compactMap { $0?["fields"] as? [String: Any] }
        #expect(pushedFields.contains { $0["note"] as? String == "edited during claim" })
        #expect(pushedFields.contains { $0["color"] as? String == "green" })

        try await device.applyAnnotationPushOutcomes(applied(second, rev: 12))
        #expect(try await claim(device).isEmpty)
        #expect(try await device.annotationQueueCounts().pending == 0)
        let ids = Set(try await device.fetchHighlights(forBookWithKey: bookKey).map(\.highlightId))
        #expect(ids == [edited, created])
        let note = try await device.highlight(withID: edited, forBookWithKey: bookKey)?.note
        #expect(note == "edited during claim")
    }

    @Test("A create queued while a claim waits on the read is pushed by that claim or the next")
    func createDuringSuspendedClaim() async throws {
        let device = try await makeDevice()
        let first = try await addHighlight(device)
        let gate = ContainerReadGate(info: ShpindexEPUBContainerInfo(opfDirectory: "OEBPS"))
        let claiming = Task {
            try await device.claimAnnotationOpsForPush(
                excluding: [], maxCount: 50, maxBytes: 1 << 20, readContainer: gate.reader
            )
        }
        await gate.waitUntilEntered()
        let late = try await addHighlight(device)
        gate.open()
        let records = try await claiming.value
        #expect(records.contains { $0.annotationId == first })
        try await device.applyAnnotationPushOutcomes(applied(records, rev: 11))
        let later = records.contains { $0.annotationId == late } ? [] : try await claim(device)
        #expect((records + later).filter { $0.annotationId == late }.count == 1)
    }

    @Test("The container is read once per book per claim, before states are read")
    func containerReadOncePerBook() async throws {
        let device = try await makeDevice()
        for n in 1...3 { _ = try await addHighlight(device, href: "OEBPS/ch\(n).xhtml") }
        let reads = ReadCounter()
        let records = try await device.claimAnnotationOpsForPush(
            excluding: [], maxCount: 50, maxBytes: 1 << 20,
            readContainer: { _ in await reads.bump(); return ShpindexEPUBContainerInfo(opfDirectory: "OEBPS") }
        )
        #expect(records.count == 3)
        #expect(await reads.count == 1)
        // Edits to synced rows and deletes need no read at all.
        try await device.applyAnnotationPushOutcomes(applied(records, rev: 11))
        try await device.removeHighlight(highlightId: records[0].annotationId)
        let deletes = try await device.claimAnnotationOpsForPush(
            excluding: [], maxCount: 50, maxBytes: 1 << 20,
            readContainer: { _ in await reads.bump(); return nil }
        )
        #expect(deletes.count == 1 && deletes[0].isDelete)
        #expect(await reads.count == 1)
    }

    // MARK: - Scope 2: merged note size

    private static let kib = 1024
    /// (note bytes, whether the pulled note replaces the local one)
    static let noteSizes: [(Int, Bool)] = [
        (64 * kib, true), (64 * kib + 1, true), (100 * kib, true), (128 * kib, true), (128 * kib + 1, false),
    ]

    @Test("Pulled notes: up to 128 KiB applied (warned above 64 KiB), over 128 KiB the local note is kept",
          arguments: Self.noteSizes)
    func mergedNoteBoundaries(bytes: Int, applies: Bool) async throws {
        let device = try await makeDevice()
        let id = UUID()
        let big = String(repeating: "a", count: bytes)
        let sync = ShpindexInkSyncClient(
            baseURL: baseURL, bearerToken: "tok",
            transport: ScriptedPullTransport(pages: [
                highlightPage(id: id, rev: 10, note: "small"), highlightPage(id: id, rev: 11, note: big),
            ]), store: device
        )
        _ = try await sync.pullChanges()
        _ = try await sync.pullChanges()
        let note = try #require(try await device.fetchHighlights(forBookWithKey: bookKey).first).note
        #expect(note == (applies ? big : "small"))
    }

    @Test("Field parsing flags notes over the push limit and over the merged limit")
    func noteFieldFlags() throws {
        func fields(_ bytes: Int) throws -> ShpindexAnnotationFields {
            let note = String(repeating: "é", count: bytes / 2) + (bytes % 2 == 1 ? "a" : "")
            #expect(note.utf8.count == bytes)
            let data = try JSONSerialization.data(withJSONObject: ["kind": "note", "note": note])
            return try #require(ShpindexAnnotationFields(payload: data))
        }
        let atPush = try fields(64 * 1024)
        #expect(atPush.note != nil && atPush.largeNoteBytes == nil && atPush.oversizedNoteBytes == nil)
        let overPush = try fields(64 * 1024 + 1)
        #expect(overPush.note != nil && overPush.largeNoteBytes == 64 * 1024 + 1 && overPush.oversizedNoteBytes == nil)
        let atMerged = try fields(128 * 1024)
        #expect(atMerged.note != nil && atMerged.largeNoteBytes == 128 * 1024)
        let overMerged = try fields(128 * 1024 + 1)
        #expect(overMerged.note == nil && overMerged.oversizedNoteBytes == 128 * 1024 + 1)
    }

    /// Task 0105 (#109 P3): sync-protocol §5 caps a note the client sends at 64 KiB
    /// and §8 lets a server-merged note reach 128 KiB. The client limits match: a
    /// merged note over 64 KiB is applied whole, and a later local edit pushes the
    /// first 64 KiB (the server would reject more), while the local copy stays whole.
    @Test("Client note limits match the spec: push 64 KiB (§5), merged 128 KiB (§8)")
    func noteLimitsMatchSpec() async throws {
        #expect(ShpindexAnnotationLocator.maxNoteBytes == 65_536)
        #expect(ShpindexAnnotationLocator.maxMergedNoteBytes == 2 * ShpindexAnnotationLocator.maxNoteBytes)

        let device = try await makeDevice()
        let id = UUID()
        let merged = String(repeating: "m", count: 100 * Self.kib)
        let sync = ShpindexInkSyncClient(
            baseURL: baseURL, bearerToken: "tok",
            transport: ScriptedPullTransport(pages: [highlightPage(id: id, rev: 10, note: merged)]), store: device
        )
        _ = try await sync.pullChanges()
        try await device.updateHighlightNote(highlightId: id, note: merged + " edited")

        let op = try #require(try await claim(device).first { $0.annotationId == id })
        let body = try #require(try JSONSerialization.jsonObject(with: op.body) as? [String: Any])
        let pushed = try #require((body["fields"] as? [String: Any])?["note"] as? String)
        #expect(pushed.utf8.count == ShpindexAnnotationLocator.maxNoteBytes)
        #expect(merged.hasPrefix(pushed))
        let local = try #require(try await device.fetchHighlights(forBookWithKey: bookKey).first).note
        #expect(local == merged + " edited")
    }

    // MARK: - Scope 3: P3s

    @Test("A delete answered merged with a server tombstone is not queued again")
    func deleteAnsweredByTombstone() async throws {
        let device = try await makeDevice()
        let id = UUID()
        try await pullSyncedHighlight(device, id: id)
        try await device.removeHighlight(highlightId: id)
        let op = try #require(try await claim(device).first { $0.annotationId == id })
        #expect(op.isDelete)
        try await device.applyAnnotationPushOutcomes([
            ShpindexAnnotationPushOutcome(
                opId: op.opId, annotationId: id, status: "merged", rev: 11, bookId: serverBookId,
                entity: ShpindexPulledAnnotation(
                    id: id, rev: 11, deleted: true, bookId: serverBookId, kind: nil, payload: nil
                )
            )
        ])
        #expect(try await claim(device).isEmpty)
        #expect(try await device.fetchHighlights(forBookWithKey: bookKey).isEmpty)
    }

    @Test("Batch lookups find every row past one 400-id chunk")
    func batchLookupAcrossChunks() async throws {
        let device = try await makeDevice()
        let count = ShpindexAnnotationBatchLookup.chunkSize + 50
        let ids = (0..<count).map { _ in UUID() }
        func rows(rev: Int64, title: String) -> [ShpindexPulledAnnotation] {
            ids.enumerated().map { n, id in
                ShpindexPulledAnnotation(
                    id: id, rev: rev, deleted: false, bookId: serverBookId, kind: .bookmark,
                    payload: Data("""
                    {"book_id":"\(serverBookId)","kind":"bookmark",
                     "locator":{"href":"OEBPS/ch\(n).xhtml","locations":{"progression":0}},
                     "title":"\(title)\(n)","file_sha256":"\(sha)","client_created_at":"2026-12-04T22:40:53Z"}
                    """.utf8)
                )
            }
        }
        _ = try await device.countedFetchesApplyingPulledAnnotations(rows(rev: 10, title: "A"), snapshot: true)
        let fetches = try await device.countedFetchesApplyingPulledAnnotations(rows(rev: 11, title: "B"), snapshot: false)
        #expect(fetches < 30)
        let bookmarks = try await device.fetchBookmarks(forBookWithKey: bookKey)
        #expect(bookmarks.count == count)
        #expect(bookmarks.allSatisfy { $0.title?.hasPrefix("B") == true })
        // A tombstone for every row, also past the first chunk, deletes them all.
        let tombstones = ids.map {
            ShpindexPulledAnnotation(id: $0, rev: 12, deleted: true, bookId: serverBookId, kind: nil, payload: nil)
        }
        _ = try await device.countedFetchesApplyingPulledAnnotations(tombstones, snapshot: false)
        #expect(try await device.fetchBookmarks(forBookWithKey: bookKey).isEmpty)
    }

    @Test("Hrefs already container-relative outside the OPF directory are not prefixed")
    func containerRelativeOutsideOPF() {
        let f = ShpindexAnnotationLocator.containerRelativeHref
        let entries: Set<String> = ["OEBPS/content.opf", "OEBPS/ch1.xhtml", "Text/ch2.xhtml", "both.xhtml", "OEBPS/both.xhtml"]
        #expect(f("Text/ch2.xhtml", "OEBPS", entries) == "Text/ch2.xhtml")
        #expect(f("Text/ch2.xhtml#p3", "OEBPS", entries) == "Text/ch2.xhtml#p3")
        #expect(f("ch1.xhtml", "OEBPS", entries) == "OEBPS/ch1.xhtml")
        // Both readings name a file: the legacy OPF-relative one wins, as before.
        #expect(f("both.xhtml", "OEBPS", entries) == "OEBPS/both.xhtml")
        // No entry list: unchanged from task 0098.
        #expect(f("Text/ch2.xhtml", "OEBPS", []) == "OEBPS/Text/ch2.xhtml")
        #expect(ShpindexEPUBContainerInfo.bounded((0...ShpindexEPUBContainerInfo.maxEntries).map { "f\($0)" }).isEmpty)
        #expect(ShpindexEPUBContainerInfo.bounded(["a", "b"]) == ["a", "b"])
    }
}

private actor ReadCounter {
    private(set) var count = 0
    func bump() { count += 1 }
}
