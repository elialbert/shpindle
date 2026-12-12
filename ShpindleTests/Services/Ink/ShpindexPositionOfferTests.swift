// Purpose: Position offers (task 0101, booksync §16.6). A push conflict or a pull
// while a local op is pending keeps the local position and records an offer; Go
// and Stay push on the offer's rev; an answered rev is never offered again; offers
// survive relaunch; a newer offer replaces an older one; PDF pages work too.

import CoreGraphics
import Foundation
import SwiftData
import Testing
@testable import Shpindle

/// Own feed: a queue of pages. Push: a queue of per-op replies (default `applied`).
private actor OfferTransport: ShpindexHTTPTransport {
    enum Reply: Sendable { case applied(rev: Int64), conflict(entity: String) }

    private var ownChanges: [String]
    private var replies: [Reply]
    /// Each pushed op as JSON (`[String: Any]` is not Sendable across the actor).
    private var pushedOps: [Data] = []

    init(ownChanges: [String] = [], replies: [Reply] = []) {
        self.ownChanges = ownChanges
        self.replies = replies
    }

    func queue(page: String) { ownChanges.append(page) }
    func queue(reply: Reply) { replies.append(reply) }
    func pushedOpData() -> [Data] { pushedOps }

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        switch request.url.path {
        case "/v1/sync/changes":
            let empty = #"{"changes":[],"cursor":"i:ep1:tenantA:5","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":5}"#
            let body = ownChanges.isEmpty ? empty : ownChanges.removeFirst()
            // A queued "410:<json>" page answers 410 with that body (task 0105).
            if body.hasPrefix("410:") {
                return ShpindexHTTPResponse(statusCode: 410, body: Data(body.dropFirst(4).utf8))
            }
            return ShpindexHTTPResponse(statusCode: 200, body: Data(body.utf8))
        case "/v1/team/changes":
            return ShpindexHTTPResponse(
                statusCode: 200, body: Data(#"{"changes":[],"cursor":"t:1","has_more":false,"head_rev":0}"#.utf8)
            )
        case "/v1/sync/push":
            let ops = (try? JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any])?["ops"]
                as? [[String: Any]] ?? []
            pushedOps.append(contentsOf: ops.compactMap { try? JSONSerialization.data(withJSONObject: $0) })
            var results: [String] = []
            for op in ops {
                let opId = op["op_id"] as? String ?? ""
                let bookId = op["book_id"] as? String ?? ""
                switch replies.isEmpty ? .applied(rev: 50) : replies.removeFirst() {
                case .applied(let rev):
                    results.append(#"{"op_id":"\#(opId)","status":"applied","id":"\#(bookId)","rev":\#(rev)}"#)
                case .conflict(let entity):
                    results.append(#"{"op_id":"\#(opId)","status":"conflict","id":"\#(bookId)","entity":\#(entity)}"#)
                }
            }
            let body = #"{"results":[\#(results.joined(separator: ","))],"head_rev":60}"#
            return ShpindexHTTPResponse(statusCode: 200, body: Data(body.utf8))
        default:
            throw ShpindexSyncError.httpError(statusCode: 404, message: "unrouted \(request.url.path)")
        }
    }
}

@Suite("Shpindex position offers (task 0101)")
struct ShpindexPositionOfferTests {

    private let baseURL = URL(string: "https://sync.example.test")!
    private let serverBookId = "6f1c2a8e-0b7d-4f43-9a51-3c0de2b1a101"
    private let sha = String(repeating: "d", count: 64)

    private var fingerprint: DocumentFingerprint {
        DocumentFingerprint(contentSHA256: sha, fileByteCount: 2048, format: .epub)
    }

    private var pdfFingerprint: DocumentFingerprint {
        DocumentFingerprint(contentSHA256: sha, fileByteCount: 4096, format: .pdf)
    }

    // MARK: - Fixtures

    private func link(_ persistence: PersistenceActor, fingerprint: DocumentFingerprint) async throws {
        let record = BookRecord(
            fingerprintKey: fingerprint.canonicalKey, title: "Offered", author: nil, coverImagePath: nil,
            fingerprint: fingerprint, provenance: PersistenceTestHelper.makeProvenance(), addedAt: Date()
        )
        _ = try await persistence.insertBook(record)
        #expect(try await persistence.prepareInkSyncAccount("acct", reset: false))
        let json = """
        {"id":"\(serverBookId)","rev":3,"title":"Offered","authors":[],
         "file":{"sha256":"\(fingerprint.contentSHA256)","size":\(fingerprint.fileByteCount),"fingerprint":"\(fingerprint.canonicalKey)"}}
        """
        let book = try JSONDecoder().decode(ShpindexLibraryBook.self, from: Data(json.utf8))
        try await persistence.linkShpindexLibraryBook(book, fingerprint: fingerprint, accountKey: "acct")
    }

    private func makeLinked(format: BookFormat = .epub) async throws -> PersistenceActor {
        let persistence = try PersistenceTestHelper.makePersistence()
        try await link(persistence, fingerprint: format == .pdf ? pdfFingerprint : fingerprint)
        return persistence
    }

    private func saveLocal(_ persistence: PersistenceActor, href: String = "ch5.xhtml", progression: Double = 0.55) async throws {
        let legacy = Shpindle.Locator(
            bookFingerprint: fingerprint, href: href, progression: progression,
            totalProgression: 0.37, cfi: nil, page: nil, charOffsetUTF16: nil,
            charRangeStartUTF16: nil, charRangeEndUTF16: nil, textQuote: nil,
            textContextBefore: nil, textContextAfter: nil
        )
        let envelope = ShpindleLocator(
            fingerprintKey: fingerprint.canonicalKey, originalFormat: .epub, engine: .readium,
            readiumLocatorJSON: #"{"href":"\#(href)","type":"application/xhtml+xml","locations":{"progression":\#(progression)}}"#,
            legacyLocator: legacy
        )
        try await persistence.saveShpindleLocator(
            bookFingerprintKey: fingerprint.canonicalKey, shpindleLocator: envelope,
            legacyLocator: legacy, deviceId: "device-1"
        )
    }

    private func savePDFPage(_ persistence: PersistenceActor, page: Int) async throws {
        let locator = Shpindle.Locator(
            bookFingerprint: pdfFingerprint, href: nil, progression: nil, totalProgression: 0.1,
            cfi: nil, page: page, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil
        )
        try await persistence.savePosition(
            bookFingerprintKey: pdfFingerprint.canonicalKey, locator: locator, deviceId: "device-1"
        )
    }

    private func positionJSON(
        rev: Int64, href: String = "ch9.xhtml", total: Double = 0.51, device: String = "iPad", fileSha: String? = nil
    ) -> String {
        """
        {"type":"position","id":"\(serverBookId)","rev":\(rev),"deleted":false,
         "data":{"book_id":"\(serverBookId)",
                 "locator":{"href":"\(href)","type":"application/xhtml+xml","locations":{"progression":0.2,"totalProgression":\(total)}},
                 "file_sha256":"\(fileSha ?? sha)","device_id":"other","device_name":"\(device)",
                 "client_time":"2030-12-01T10:00:00Z","updated_at":"2030-12-01T10:00:01Z"}}
        """
    }

    private func pdfPositionJSON(rev: Int64, page: Int, fileSha: String? = nil) -> String {
        """
        {"type":"position","id":"\(serverBookId)","rev":\(rev),"deleted":false,
         "data":{"book_id":"\(serverBookId)",
                 "locator":{"href":"publication.pdf","type":"application/pdf","locations":{"position":\(page),"totalProgression":0.8}},
                 "file_sha256":"\(fileSha ?? sha)","device_id":"other","device_name":"Mac",
                 "client_time":"2030-12-01T10:00:00Z","updated_at":"2030-12-01T10:00:01Z"}}
        """
    }

    private func page(_ rows: String...) -> String {
        #"{"changes":[\#(rows.joined(separator: ","))],"cursor":"i:ep1:tenantA:70","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":70}"#
    }

    private func positionOps(_ transport: OfferTransport) async -> [[String: Any]] {
        await transport.pushedOpData()
            .compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            .filter { $0["type"] as? String == "position" }
    }

    private func client(_ persistence: PersistenceActor, _ transport: OfferTransport) -> ShpindexInkSyncClient {
        ShpindexInkSyncClient(baseURL: baseURL, bearerToken: "tok", transport: transport, store: persistence)
    }

    private func localHref(_ persistence: PersistenceActor) async throws -> String? {
        try await persistence.loadShpindleLocator(bookFingerprintKey: fingerprint.canonicalKey)?.legacyLocator?.href
    }

    private func locatorHref(_ op: [String: Any]) -> String? {
        ((op["fields"] as? [String: Any])?["locator"] as? [String: Any])?["href"] as? String
    }

    private func baseRev(_ op: [String: Any]) -> Int64? {
        (op["base_rev"] as? NSNumber)?.int64Value
    }

    /// Local position at ch5, push conflicts with the iPad at ch9 (rev 9).
    private func conflictedBook() async throws -> (PersistenceActor, OfferTransport, ShpindexInkSyncClient) {
        let persistence = try await makeLinked()
        try await saveLocal(persistence)
        let transport = OfferTransport(replies: [.conflict(entity: positionJSON(rev: 9))])
        let client = client(persistence, transport)
        _ = try await client.pushPositions()
        return (persistence, transport, client)
    }

    // MARK: - Recording

    @Test("A push conflict keeps the local position and records an offer")
    func conflictKeepsLocalAndRecordsOffer() async throws {
        let (persistence, _, _) = try await conflictedBook()

        #expect(try await localHref(persistence) == "ch5.xhtml")
        let offer = try #require(try await persistence.openPositionOffer(bookFingerprintKey: fingerprint.canonicalKey))
        #expect(offer.bookId == serverBookId)
        #expect(offer.rev == 9)
        #expect(offer.deviceName == "iPad")
        #expect(offer.locator.href == "ch9.xhtml")
        #expect(offer.totalProgression == 0.51)
        let store = try #require(persistence as Any as? any ShpindexPositionPersisting)
        #expect(try await store.pendingPositionOpCount() == 0)
    }

    @Test("A pulled position while a local op is pending records an offer")
    func pullWithPendingRecordsOffer() async throws {
        let persistence = try await makeLinked()
        try await saveLocal(persistence)
        let transport = OfferTransport(ownChanges: [page(positionJSON(rev: 7))])
        _ = try await client(persistence, transport).pullChanges()

        #expect(try await localHref(persistence) == "ch5.xhtml")
        let offer = try #require(try await persistence.openPositionOffer(bookFingerprintKey: fingerprint.canonicalKey))
        #expect(offer.rev == 7)
        #expect(offer.locator.href == "ch9.xhtml")
    }

    @Test("A pulled position with nothing pending is adopted silently")
    func noPendingPullAdoptsSilently() async throws {
        let persistence = try await makeLinked()
        let transport = OfferTransport(ownChanges: [page(positionJSON(rev: 7))])
        _ = try await client(persistence, transport).syncAll()

        #expect(try await localHref(persistence) == "ch9.xhtml")
        #expect(try await persistence.openPositionOffer(bookFingerprintKey: fingerprint.canonicalKey) == nil)
        #expect(await positionOps(transport).isEmpty)
    }

    @Test("A newer offer replaces an older one")
    func newerOfferReplacesOlder() async throws {
        let persistence = try await makeLinked()
        try await saveLocal(persistence)
        let transport = OfferTransport(ownChanges: [
            page(positionJSON(rev: 7)),
            page(positionJSON(rev: 8, href: "ch11.xhtml", total: 0.66, device: "Mac")),
        ])
        let client = client(persistence, transport)
        _ = try await client.pullChanges()
        _ = try await client.pullChanges()

        let offer = try #require(try await persistence.openPositionOffer(bookFingerprintKey: fingerprint.canonicalKey))
        #expect(offer.rev == 8)
        #expect(offer.locator.href == "ch11.xhtml")
        #expect(offer.deviceName == "Mac")
        #expect(try await localHref(persistence) == "ch5.xhtml")
    }

    @Test("No offer when the other device is at the same place")
    func samePlaceIsNotOffered() async throws {
        let persistence = try await makeLinked()
        try await saveLocal(persistence, href: "ch9.xhtml", progression: 0.2)
        let transport = OfferTransport(ownChanges: [page(positionJSON(rev: 7))])
        _ = try await client(persistence, transport).pullChanges()
        #expect(try await persistence.openPositionOffer(bookFingerprintKey: fingerprint.canonicalKey) == nil)
    }

    // MARK: - Answers

    @Test("Go moves the local position to the offer and pushes it on the offer rev")
    func goPushesOfferOnOfferRev() async throws {
        let (persistence, transport, client) = try await conflictedBook()
        #expect(try await persistence.answerPositionOffer(bookId: serverBookId, rev: 9, answer: .go))

        #expect(try await localHref(persistence) == "ch9.xhtml")
        _ = try await client.pushPositions()
        let op = try #require(await positionOps(transport).last)
        #expect(baseRev(op) == 9)
        #expect(locatorHref(op) == "ch9.xhtml")
        #expect(try await persistence.openPositionOffer(bookFingerprintKey: fingerprint.canonicalKey) == nil)
    }

    @Test("Stay keeps the local position and pushes it on the offer rev")
    func stayPushesLocalOnOfferRev() async throws {
        let (persistence, transport, client) = try await conflictedBook()
        #expect(try await persistence.answerPositionOffer(bookId: serverBookId, rev: 9, answer: .stay))

        #expect(try await localHref(persistence) == "ch5.xhtml")
        _ = try await client.pushPositions()
        let op = try #require(await positionOps(transport).last)
        #expect(baseRev(op) == 9)
        #expect(locatorHref(op) == "ch5.xhtml")
        #expect(try await persistence.openPositionOffer(bookFingerprintKey: fingerprint.canonicalKey) == nil)
    }

    @Test("An answered rev is never offered again; a newer rev is")
    func answeredRevNotReoffered() async throws {
        let (persistence, _, _) = try await conflictedBook()
        #expect(try await persistence.answerPositionOffer(bookId: serverBookId, rev: 9, answer: .stay))
        #expect(try await persistence.answerPositionOffer(bookId: serverBookId, rev: 9, answer: .go) == false)

        let store = try #require(persistence as Any as? any ShpindexPositionPersisting)
        let records = try await store.claimPositionOpsForPush()
        let op = try #require(records.first)
        let rev9 = try #require(try JSONDecoder().decode(ShpindexSyncChangeItem.self, from: Data(positionJSON(rev: 9).utf8)).toPositionRecord())
        try await store.applyPositionPushConflict(opId: op.opId, bookId: serverBookId, server: rev9)
        #expect(try await persistence.openPositionOffer(bookFingerprintKey: fingerprint.canonicalKey) == nil)

        let rev12 = try #require(try JSONDecoder().decode(
            ShpindexSyncChangeItem.self, from: Data(positionJSON(rev: 12, href: "ch12.xhtml").utf8)
        ).toPositionRecord())
        try await store.applyPositionPushConflict(opId: UUID(), bookId: serverBookId, server: rev12)
        #expect(try await persistence.openPositionOffer(bookFingerprintKey: fingerprint.canonicalKey)?.rev == 12)
    }

    @Test("Reading on with an open offer does not silently replace the offered position")
    func readingOnKeepsLosingBase() async throws {
        let (persistence, transport, client) = try await conflictedBook()
        let firstBase = try #require(await positionOps(transport).first.flatMap(baseRev))
        await transport.queue(reply: .conflict(entity: positionJSON(rev: 9)))
        try await saveLocal(persistence, href: "ch6.xhtml")
        _ = try await client.pushPositions()

        let op = try #require(await positionOps(transport).last)
        #expect(locatorHref(op) == "ch6.xhtml")
        #expect(baseRev(op) == firstBase)
        #expect(try await persistence.openPositionOffer(bookFingerprintKey: fingerprint.canonicalKey)?.rev == 9)
    }

    @Test("A dismissed offer is still open on the next open and after relaunch")
    func offerSurvivesRelaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = ModelConfiguration(url: directory.appendingPathComponent("default.store"))

        do {
            let container = try ModelContainerFactory.makeContainer(
                schema: Schema(SchemaV16.models), configuration: configuration
            )
            let persistence = PersistenceActor(modelContainer: container)
            try await link(persistence, fingerprint: fingerprint)
            try await saveLocal(persistence)
            let transport = OfferTransport(replies: [.conflict(entity: positionJSON(rev: 9))])
            _ = try await client(persistence, transport).pushPositions()
            #expect(try await persistence.openPositionOffer(bookFingerprintKey: fingerprint.canonicalKey)?.rev == 9)
        }

        let reopened = PersistenceActor(modelContainer: try ModelContainerFactory.makeContainer(
            schema: Schema(SchemaV16.models), configuration: configuration
        ))
        let offer = try #require(try await reopened.openPositionOffer(bookFingerprintKey: fingerprint.canonicalKey))
        #expect(offer.rev == 9)
        #expect(offer.deviceName == "iPad")
        #expect(offer.locator.href == "ch9.xhtml")
    }

    // MARK: - PDF

    @Test("PDF pages push, conflict into an offer, and Go moves to the offered page")
    func pdfOfferRoundTrip() async throws {
        let persistence = try await makeLinked(format: .pdf)
        try await savePDFPage(persistence, page: 4)
        let transport = OfferTransport(replies: [.conflict(entity: pdfPositionJSON(rev: 9, page: 12))])
        let client = client(persistence, transport)
        _ = try await client.pushPositions()

        let pushed = try #require(await positionOps(transport).first)
        let locator = try #require((pushed["fields"] as? [String: Any])?["locator"] as? [String: Any])
        #expect(locator["href"] as? String == "publication.pdf")
        #expect(((locator["locations"] as? [String: Any])?["position"] as? NSNumber)?.intValue == 5)

        #expect(try await persistence.loadPosition(bookFingerprintKey: pdfFingerprint.canonicalKey)?.page == 4)
        let offer = try #require(try await persistence.openPositionOffer(bookFingerprintKey: pdfFingerprint.canonicalKey))
        #expect(offer.locator.page == 11)
        #expect(offer.deviceName == "Mac")

        #expect(try await persistence.answerPositionOffer(bookId: serverBookId, rev: 9, answer: .go))
        #expect(try await persistence.loadPosition(bookFingerprintKey: pdfFingerprint.canonicalKey)?.page == 11)
        _ = try await client.pushPositions()
        let goOp = try #require(await positionOps(transport).last)
        #expect(baseRev(goOp) == 9)
    }

    @Test("PDF locators round-trip through the position form")
    func pdfLocatorForm() throws {
        let data = try #require(ShpindexPositionLocator.pdfLocator(page: 0, totalProgression: 0.25))
        #expect(ShpindexPositionLocator.pdfPage(of: data) == 0)
        let fragmentOnly = Data(#"{"href":"publication.pdf","locations":{"fragments":["page=7"]}}"#.utf8)
        #expect(ShpindexPositionLocator.pdfPage(of: fragmentOnly) == 6)
        #expect(ShpindexPositionLocator.pdfLocator(page: -1, totalProgression: nil) == nil)
    }

    // MARK: - Task 0105 follow-ups

    private func tombstoneJSON(rev: Int64) -> String {
        #"{"type":"position","id":"\#(serverBookId)","rev":\#(rev),"deleted":true,"data":{"book_id":"\#(serverBookId)"}}"#
    }

    /// A new-epoch snapshot page (§9 epoch_changed) holding `rows`.
    private func epochSnapshot(_ rows: String...) -> String {
        #"{"changes":[\#(rows.joined(separator: ","))],"cursor":"i:ep2:tenantA:20","epoch":"ep2","tenant_id":"tenantA","has_more":false,"head_rev":20}"#
    }

    private var epochChanged: String { #"410:{"error":"cursor_expired","reason":"epoch_changed"}"# }

    @Test("Go on a book deleted from this device closes the offer and pushes nothing (task 0123)")
    func goOnDeletedBookClosesOffer() async throws {
        let (persistence, _, _) = try await conflictedBook()
        try await persistence.deleteBook(fingerprintKey: fingerprint.canonicalKey)

        // The link is intact but the book is gone: Go has nowhere to go.
        #expect(try await persistence.answerPositionOffer(bookId: serverBookId, rev: 9, answer: .go))
        let store = try #require(persistence as Any as? any ShpindexPositionPersisting)
        #expect(try await store.pendingPositionOpCount() == 0)

        // The book comes back: the closed offer is not shown again.
        let record = BookRecord(
            fingerprintKey: fingerprint.canonicalKey, title: "Offered", author: nil, coverImagePath: nil,
            fingerprint: fingerprint, provenance: PersistenceTestHelper.makeProvenance(), addedAt: Date()
        )
        _ = try await persistence.insertBook(record)
        #expect(try await persistence.openPositionOffer(bookFingerprintKey: fingerprint.canonicalKey) == nil)
    }

    @Test("Go on a book that is no longer linked closes the offer and pushes nothing (task 0123)")
    func goOnUnlinkedBookClosesOffer() async throws {
        let container = try PersistenceTestHelper.makeContainer()
        let persistence = PersistenceActor(modelContainer: container)
        try await link(persistence, fingerprint: fingerprint)
        try await saveLocal(persistence)
        let transport = OfferTransport(replies: [.conflict(entity: positionJSON(rev: 9))])
        _ = try await client(persistence, transport).pushPositions()
        try await persistence.deleteBook(fingerprintKey: fingerprint.canonicalKey)
        // The link goes away without the purge that would close the offer.
        let context = ModelContext(container)
        let linked = try #require(try context.fetch(FetchDescriptor<ShpindexSyncedBook>()).first)
        linked.purged = true
        try context.save()

        #expect(try await persistence.answerPositionOffer(bookId: serverBookId, rev: 9, answer: .go))
        let store = try #require(persistence as Any as? any ShpindexPositionPersisting)
        #expect(try await store.pendingPositionOpCount() == 0)
        // Answered: a second answer finds nothing open.
        #expect(try await persistence.answerPositionOffer(bookId: serverBookId, rev: 9, answer: .go) == false)
    }

    @Test("Reading an offer the file cannot show does not write; closing it is a separate step (task 0123)")
    func readingAnUnfittingOfferDoesNotSave() async throws {
        let pdfSha = String(repeating: "0", count: 58) + "123456"
        let pdf = DocumentFingerprint(contentSHA256: pdfSha, fileByteCount: 4096, format: .pdf)
        let url = ImportedBookFileURL.resolve(fingerprintKey: pdf.canonicalKey, format: "pdf")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.threePagePDF().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let persistence = try PersistenceTestHelper.makePersistence()
        try await link(persistence, fingerprint: pdf)
        // Offer a page the file has, then shrink the file under it.
        let transport = OfferTransport(replies: [.conflict(entity: pdfPositionJSON(rev: 9, page: 3, fileSha: pdfSha))])
        let localPage = Shpindle.Locator(
            bookFingerprint: pdf, href: nil, progression: nil, totalProgression: 0.1,
            cfi: nil, page: 0, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil
        )
        try await persistence.savePosition(bookFingerprintKey: pdf.canonicalKey, locator: localPage, deviceId: "device-1")
        _ = try await client(persistence, transport).pushPositions()
        let offer = try #require(try await persistence.openPositionOffer(bookFingerprintKey: pdf.canonicalKey))
        PersistenceActor.pdfPageCounts.forget(pdf.canonicalKey)
        // A one page file: the offered page 2 is now past the end.
        try FileManager.default.removeItem(at: url)
        try Self.threePagePDF(pages: 1).write(to: url)

        for _ in 0..<2 {
            guard case .unfitting(let bookId, let rev, _) = try await persistence.readPositionOffer(bookFingerprintKey: pdf.canonicalKey)
            else { Issue.record("expected an unfitting offer"); return }
            #expect(bookId == offer.bookId && rev == offer.rev)
        }
        guard case .unfitting(_, _, let seen) = try await persistence.readPositionOffer(bookFingerprintKey: pdf.canonicalKey)
        else { Issue.record("expected an unfitting offer"); return }
        // The offer was replaced after the read (an epoch reset can reuse the rev):
        // closing what was seen must leave it open.
        try await persistence.closeUnfittingPositionOffer(
            bookId: offer.bookId, rev: offer.rev, locatorData: Data("replaced".utf8))
        guard case .unfitting = try await persistence.readPositionOffer(bookFingerprintKey: pdf.canonicalKey)
        else { Issue.record("a replaced offer must stay open"); return }
        try await persistence.closeUnfittingPositionOffer(bookId: offer.bookId, rev: offer.rev, locatorData: seen)
        #expect(try await persistence.readPositionOffer(bookFingerprintKey: pdf.canonicalKey) == .none)
    }

    @Test("A PDF's page count is read once per book (task 0123)")
    func pdfPageCountIsCached() {
        let cache = PDFPageCountCache()
        var loads = 0
        let load: () -> Int? = { loads += 1; return 7 }
        #expect(cache.count(for: "k", load: load) == 7)
        #expect(cache.count(for: "k", load: load) == 7)
        #expect(loads == 1)
        // An unreadable file is not remembered.
        var failures = 0
        #expect(cache.count(for: "bad", load: { failures += 1; return nil }) == nil)
        #expect(cache.count(for: "bad", load: { failures += 1; return nil }) == nil)
        #expect(failures == 2)
    }

    @Test("A deleted server position clears the open offer")
    func tombstoneClearsOffer() async throws {
        let persistence = try await makeLinked()
        try await saveLocal(persistence)
        let transport = OfferTransport(ownChanges: [page(positionJSON(rev: 7)), page(tombstoneJSON(rev: 8))])
        let client = client(persistence, transport)
        _ = try await client.pullChanges()
        #expect(try await persistence.openPositionOffer(bookFingerprintKey: fingerprint.canonicalKey)?.rev == 7)

        _ = try await client.pullChanges()
        #expect(try await persistence.openPositionOffer(bookFingerprintKey: fingerprint.canonicalKey) == nil)
        #expect(try await localHref(persistence) == "ch5.xhtml")
    }

    @Test("A gone push answer clears the open offer")
    func goneClearsOffer() async throws {
        let (persistence, _, _) = try await conflictedBook()
        try await saveLocal(persistence, href: "ch6.xhtml")
        let store = try #require(persistence as Any as? any ShpindexPositionPersisting)
        let op = try #require(try await store.claimPositionOpsForPush().first)
        try await store.dropPositionOp(opId: op.opId, bookId: serverBookId, gone: true)
        #expect(try await persistence.openPositionOffer(bookFingerprintKey: fingerprint.canonicalKey) == nil)
    }

    @Test("A position for a different file (file_sha256) is never offered")
    func differentFileIsNotOffered() async throws {
        let persistence = try await makeLinked()
        try await saveLocal(persistence)
        let other = String(repeating: "a", count: 64)
        let transport = OfferTransport(ownChanges: [page(positionJSON(rev: 7, fileSha: other))])
        _ = try await client(persistence, transport).pullChanges()
        #expect(try await persistence.openPositionOffer(bookFingerprintKey: fingerprint.canonicalKey) == nil)
        #expect(try await localHref(persistence) == "ch5.xhtml")

        // The same file in upper case is still the same file.
        await transport.queue(page: page(positionJSON(rev: 8, fileSha: sha.uppercased())))
        _ = try await client(persistence, transport).pullChanges()
        #expect(try await persistence.openPositionOffer(bookFingerprintKey: fingerprint.canonicalKey)?.rev == 8)
    }

    @Test("A PDF offer past the last page of the local file is dropped", arguments: [(2, true), (3, false), (12, false)])
    func pdfPageOutOfRangeDropped(offeredPage: Int, kept: Bool) async throws {
        // Own hash, so the PDF file written here is seen by this test only.
        let pdfSha = String(repeating: "0", count: 58) + String(format: "%06d", 105_000 + offeredPage)
        let pdf = DocumentFingerprint(contentSHA256: pdfSha, fileByteCount: 4096, format: .pdf)
        let url = ImportedBookFileURL.resolve(fingerprintKey: pdf.canonicalKey, format: "pdf")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.threePagePDF().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let persistence = try PersistenceTestHelper.makePersistence()
        try await link(persistence, fingerprint: pdf)
        let locator = Shpindle.Locator(
            bookFingerprint: pdf, href: nil, progression: nil, totalProgression: 0.1,
            cfi: nil, page: 0, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil
        )
        try await persistence.savePosition(bookFingerprintKey: pdf.canonicalKey, locator: locator, deviceId: "device-1")
        // `position` is 1-based: page N+1 is the 0-based page N.
        let transport = OfferTransport(replies: [.conflict(entity: pdfPositionJSON(rev: 9, page: offeredPage + 1, fileSha: pdfSha))])
        _ = try await client(persistence, transport).pushPositions()

        let offer = try await persistence.openPositionOffer(bookFingerprintKey: pdf.canonicalKey)
        #expect((offer?.locator.page == offeredPage) == kept)
        #expect((offer == nil) == !kept)
    }

    private static func threePagePDF(pages: Int = 3) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        for _ in 0..<pages {
            context.beginPDFPage(nil)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    @Test("After an epoch reset an old answered rev does not suppress a lower new-epoch offer")
    func epochResetDoesNotSuppressNewOffer() async throws {
        let (persistence, transport, client) = try await conflictedBook()
        #expect(try await persistence.answerPositionOffer(bookId: serverBookId, rev: 9, answer: .stay))
        // Stay queued a push; before it is sent the server is restored and revs restart.
        await transport.queue(page: epochChanged)
        await transport.queue(page: epochSnapshot(positionJSON(rev: 3, href: "ch12.xhtml", device: "Mac")))
        _ = try await client.pullChanges()

        let offer = try #require(try await persistence.openPositionOffer(bookFingerprintKey: fingerprint.canonicalKey))
        #expect(offer.rev == 3)
        #expect(offer.locator.href == "ch12.xhtml")
        #expect(try await localHref(persistence) == "ch5.xhtml")
    }

    @Test("After an epoch reset an answer to the old offer does not answer a new one with the same rev")
    func epochResetStaleAnswerIgnored() async throws {
        let (persistence, transport, client) = try await conflictedBook()
        let shown = try #require(try await persistence.openPositionOffer(bookFingerprintKey: fingerprint.canonicalKey))
        #expect(shown.rev == 9 && shown.locator.href == "ch9.xhtml")
        try await saveLocal(persistence, href: "ch6.xhtml")
        await transport.queue(page: epochChanged)
        await transport.queue(page: epochSnapshot(positionJSON(rev: 9, href: "ch12.xhtml", device: "Mac")))
        _ = try await client.pullChanges()

        // The reader still shows the old ch9 offer; Go on it must not answer the ch12 one.
        #expect(try await persistence.answerPositionOffer(
            bookId: serverBookId, rev: 9, answer: .go, shown: shown.locatorData
        ) == false)
        let current = try #require(try await persistence.openPositionOffer(bookFingerprintKey: fingerprint.canonicalKey))
        #expect(current.rev == 9 && current.locator.href == "ch12.xhtml")
        #expect(try await localHref(persistence) == "ch6.xhtml")

        #expect(try await persistence.answerPositionOffer(
            bookId: serverBookId, rev: 9, answer: .go, shown: current.locatorData
        ))
        #expect(try await localHref(persistence) == "ch12.xhtml")
    }
}
