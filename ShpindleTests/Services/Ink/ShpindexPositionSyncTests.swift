// Purpose: Reading-position sync with Shpindex (task 92). A linked book's Readium
// position reaches the push request as a spec-shaped `position` op (booksync §6,
// §16.5), and a fresh device adopts a pulled position for a linked book (§16.6).

import Foundation
import SwiftData
import Testing
@testable import Shpindle

/// Routes by path so tests do not depend on the exact request order of `syncAll()`.
private actor RoutingShpindexTransport: ShpindexHTTPTransport {
    private(set) var recordedRequests: [ShpindexHTTPRequest] = []
    private var ownChanges: [String]
    private let pushStatus: String

    init(ownChanges: [String] = [], pushStatus: String = "applied") {
        self.ownChanges = ownChanges
        self.pushStatus = pushStatus
    }

    static let emptyOwnPage = """
    {"changes":[],"cursor":"i:ep1:tenantA:5","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":5}
    """

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        recordedRequests.append(request)
        switch request.url.path {
        case "/v1/sync/changes":
            let body = ownChanges.isEmpty ? Self.emptyOwnPage : ownChanges.removeFirst()
            return ShpindexHTTPResponse(statusCode: 200, body: Data(body.utf8))
        case "/v1/team/changes":
            let body = #"{"changes":[],"cursor":"t:1","has_more":false,"head_rev":0}"#
            return ShpindexHTTPResponse(statusCode: 200, body: Data(body.utf8))
        case "/v1/sync/push":
            let ops = (try? JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any])?["ops"]
                as? [[String: Any]] ?? []
            let results = ops.map { op -> [String: Any] in
                var result: [String: Any] = ["op_id": op["op_id"] ?? "", "status": pushStatus, "rev": 42]
                if let bookId = op["book_id"] { result["book_id"] = bookId; result["id"] = bookId }
                return result
            }
            let body = try JSONSerialization.data(withJSONObject: ["results": results, "head_rev": 42])
            return ShpindexHTTPResponse(statusCode: 200, body: body)
        default:
            throw ShpindexSyncError.httpError(statusCode: 404, message: "unrouted \(request.url.path)")
        }
    }

    func pushBodyData() -> [Data] {
        recordedRequests.filter { $0.url.path == "/v1/sync/push" }.compactMap(\.body)
    }
}

private func parsePushBodies(_ bodies: [Data]) -> [[String: Any]] {
    bodies.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
}

@Suite("Shpindex reading-position sync (task 92)")
struct ShpindexPositionSyncTests {

    private let baseURL = URL(string: "https://sync.example.test")!
    private let serverBookId = "6f1c2a8e-0b7d-4f43-9a51-3c0de2b1a777"
    private let sha = String(repeating: "b", count: 64)

    private var fingerprint: DocumentFingerprint {
        DocumentFingerprint(contentSHA256: sha, fileByteCount: 2048, format: .epub)
    }

    private func makeLinkedPersistence() async throws -> PersistenceActor {
        let persistence = try PersistenceTestHelper.makePersistence()
        _ = try await PersistenceTestHelper.insertBook(persistence: persistence, sha: sha, byteCount: 2048)
        #expect(try await persistence.prepareInkSyncAccount("acct", reset: false))
        let json = """
        {"id":"\(serverBookId)","rev":3,"title":"Linked","authors":[],
         "file":{"sha256":"\(sha)","size":2048,"fingerprint":"\(fingerprint.canonicalKey)"}}
        """
        let book = try JSONDecoder().decode(ShpindexLibraryBook.self, from: Data(json.utf8))
        try await persistence.linkShpindexLibraryBook(book, fingerprint: fingerprint, accountKey: "acct")
        return persistence
    }

    private func saveReadiumPosition(_ persistence: PersistenceActor, totalProgression: Double = 0.37) async throws {
        let legacy = Shpindle.Locator(
            bookFingerprint: fingerprint, href: "ch5.xhtml", progression: 0.55,
            totalProgression: totalProgression, cfi: nil, page: nil, charOffsetUTF16: nil,
            charRangeStartUTF16: nil, charRangeEndUTF16: nil, textQuote: nil,
            textContextBefore: nil, textContextAfter: nil
        )
        let envelope = ShpindleLocator(
            fingerprintKey: fingerprint.canonicalKey, originalFormat: .epub, engine: .readium,
            readiumLocatorJSON: #"{"href":"/ch5.xhtml","type":"application/xhtml+xml","locations":{"progression":0.55,"position":9}}"#,
            legacyLocator: legacy
        )
        try await persistence.saveShpindleLocator(
            bookFingerprintKey: fingerprint.canonicalKey, shpindleLocator: envelope,
            legacyLocator: legacy, deviceId: "device-1"
        )
    }

    @Test("Reading a linked book pushes a spec-shaped position op")
    func linkedBookPositionIsPushed() async throws {
        let persistence = try await makeLinkedPersistence()
        try await saveReadiumPosition(persistence)

        let transport = RoutingShpindexTransport()
        let client = ShpindexInkSyncClient(baseURL: baseURL, bearerToken: "tok", transport: transport, store: persistence)
        _ = try await client.syncAll()

        let ops = parsePushBodies(await transport.pushBodyData()).flatMap { ($0["ops"] as? [[String: Any]]) ?? [] }
        let op = try #require(ops.first { $0["type"] as? String == "position" })
        #expect(Set(op.keys) == ["op_id", "type", "action", "book_id", "base_rev", "fields"])
        #expect(op["action"] as? String == "set")
        #expect(op["book_id"] as? String == serverBookId)
        #expect((op["base_rev"] as? NSNumber)?.int64Value == 0)
        #expect(UUID(uuidString: op["op_id"] as? String ?? "") != nil)

        let fields = try #require(op["fields"] as? [String: Any])
        #expect(Set(fields.keys) == ["locator", "file_sha256", "client_time"])
        #expect(fields["file_sha256"] as? String == sha)
        #expect(ISO8601DateFormatter().date(from: fields["client_time"] as? String ?? "") != nil)
        let locator = try #require(fields["locator"] as? [String: Any])
        // §5 locator rules: href has no leading "/", totalProgression carried for restore.
        #expect(locator["href"] as? String == "ch5.xhtml")
        let locations = try #require(locator["locations"] as? [String: Any])
        #expect((locations["totalProgression"] as? NSNumber)?.doubleValue == 0.37)
        #expect((locations["position"] as? NSNumber)?.intValue == 9)

        // Applied: nothing left to push on the next sync.
        let before = await transport.pushBodyData().count
        _ = try await client.syncAll()
        #expect(await transport.pushBodyData().count == before)
    }

    @Test("A position for an unlinked book is not pushed")
    func unlinkedBookPositionIsNotPushed() async throws {
        let persistence = try PersistenceTestHelper.makePersistence()
        _ = try await PersistenceTestHelper.insertBook(persistence: persistence, sha: sha, byteCount: 2048)
        #expect(try await persistence.prepareInkSyncAccount("acct", reset: false))
        try await saveReadiumPosition(persistence)

        let transport = RoutingShpindexTransport()
        let client = ShpindexInkSyncClient(baseURL: baseURL, bearerToken: "tok", transport: transport, store: persistence)
        _ = try await client.syncAll()
        #expect(await transport.pushBodyData().isEmpty)
    }

    private func positionPage(href: String, total: Double, rev: Int64 = 7) -> String {
        """
        {"changes":[
          {"type":"book","id":"\(serverBookId)","rev":3,"deleted":false,
           "data":{"removed":false,"file":{"sha256":"\(sha)","fingerprint":"\(fingerprint.canonicalKey)"}}},
          {"type":"position","id":"\(serverBookId)","rev":\(rev),"deleted":false,
           "data":{"book_id":"\(serverBookId)",
                   "locator":{"href":"\(href)","type":"application/xhtml+xml","locations":{"progression":0.2,"totalProgression":\(total)}},
                   "file_sha256":"\(sha)","device_id":"other","device_name":"iPad",
                   "client_time":"2026-12-01T10:00:00Z","updated_at":"2026-12-01T10:00:01Z"}}
        ],"cursor":"i:ep1:tenantA:7","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":\(rev)}
        """
    }

    @Test("A fresh device adopts a pulled position for a linked book")
    func pulledPositionIsAdopted() async throws {
        let persistence = try await makeLinkedPersistence()
        let transport = RoutingShpindexTransport(ownChanges: [positionPage(href: "ch9.xhtml", total: 0.61)])
        let client = ShpindexInkSyncClient(baseURL: baseURL, bearerToken: "tok", transport: transport, store: persistence)
        _ = try await client.syncAll()

        let envelope = try #require(try await persistence.loadShpindleLocator(bookFingerprintKey: fingerprint.canonicalKey))
        #expect(envelope.engine == .readium)
        let json = try #require(envelope.readiumLocatorJSON)
        let locator = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(locator["href"] as? String == "ch9.xhtml")
        #expect(envelope.legacyLocator?.totalProgression == 0.61)
        // Adopting a pulled position never echoes it back to the server.
        #expect(await transport.pushBodyData().isEmpty)
    }

    @Test("A pulled position does not overwrite a local position that is still pending")
    func pendingLocalPositionWins() async throws {
        let persistence = try await makeLinkedPersistence()
        try await saveReadiumPosition(persistence)
        let store = try #require(persistence as Any as? any ShpindexPositionPersisting)
        let transport = RoutingShpindexTransport(ownChanges: [positionPage(href: "ch9.xhtml", total: 0.61)])
        let client = ShpindexInkSyncClient(baseURL: baseURL, bearerToken: "tok", transport: transport, store: persistence)
        _ = try await client.pullChanges()

        let envelope = try #require(try await persistence.loadShpindleLocator(bookFingerprintKey: fingerprint.canonicalKey))
        #expect(envelope.legacyLocator?.href == "ch5.xhtml")
        #expect(try await store.pendingPositionOpCount() == 1)
    }
}

/// Review 184 P2: two positions with valid content anchors (task 0173) are the
/// same place when their chapter and anchor match, whatever progression the
/// layout they were saved in gave; and different when the anchors differ,
/// even at the same progression. Without an anchor on both, the progression
/// decides, as before.
struct ShpindexPositionSamePlaceAnchorTests {
    private func json(_ href: String, progression: Double, anchor: [String: Any]? = nil) throws -> Data {
        var locations: [String: Any] = ["progression": progression]
        if let anchor { locations["shpindleAnchor"] = anchor }
        return try JSONSerialization.data(withJSONObject: [
            "href": href, "type": "application/xhtml+xml", "locations": locations,
        ])
    }

    private func anchor(_ offset: Int) -> [String: Any] {
        ["v": 1, "offset": offset, "length": 90_000, "prefix": "the end of a ", "suffix": "sentence here"]
    }

    @Test func sameAnchorIsTheSamePlaceAcrossLayouts() throws {
        #expect(ShpindexPositionLocator.samePlace(
            try json("c1.xhtml", progression: 0.40, anchor: anchor(1234)),
            try json("c1.xhtml", progression: 0.55, anchor: anchor(1234))))
    }

    @Test func differentAnchorsAreDifferentPlacesAtTheSameProgression() throws {
        #expect(!ShpindexPositionLocator.samePlace(
            try json("c1.xhtml", progression: 0.40, anchor: anchor(1234)),
            try json("c1.xhtml", progression: 0.40, anchor: anchor(5678))))
        #expect(!ShpindexPositionLocator.samePlace(
            try json("c1.xhtml", progression: 0.40, anchor: anchor(1234)),
            try json("c2.xhtml", progression: 0.40, anchor: anchor(1234))))
    }

    @Test func withoutAnAnchorOnBothTheProgressionDecides() throws {
        #expect(ShpindexPositionLocator.samePlace(
            try json("c1.xhtml", progression: 0.40, anchor: anchor(1234)),
            try json("c1.xhtml", progression: 0.40)))
        #expect(!ShpindexPositionLocator.samePlace(
            try json("c1.xhtml", progression: 0.40, anchor: anchor(1234)),
            try json("c1.xhtml", progression: 0.55)))
        // An invalid anchor is no anchor.
        var bad = anchor(1234)
        bad["prefix"] = String(repeating: "x", count: 200)
        #expect(!ShpindexPositionLocator.samePlace(
            try json("c1.xhtml", progression: 0.40, anchor: bad),
            try json("c1.xhtml", progression: 0.55, anchor: bad)))
    }
}

/// Task 0210: the upload decision treats an anchor upgrade as a change, the
/// offer decision (`samePlace`) does not.
struct ShpindexPositionAnchorUploadTests {
    private func json(progression: Double = 0.40, position: Int? = 9, anchor: Int? = nil) throws -> Data {
        var locations: [String: Any] = ["progression": progression]
        if let position { locations["position"] = position }
        if let anchor {
            locations["shpindleAnchor"] = ["v": 1, "offset": anchor, "length": 90_000,
                                           "prefix": "the end of a ", "suffix": "sentence here"] as [String: Any]
        }
        return try JSONSerialization.data(withJSONObject: [
            "href": "c1.xhtml", "type": "application/xhtml+xml", "locations": locations,
        ])
    }

    @Test func anchoredLocalOverUnanchoredServerIsPushed() throws {
        let local = try json(anchor: 1234), server = try json()
        #expect(!ShpindexPositionLocator.isRedundantUpload(local, over: server))
        // The offer path still calls it the same place: no prompt.
        #expect(ShpindexPositionLocator.samePlace(local, server))
    }

    @Test func unanchoredLocalOverAnchoredServerIsNeverPushed() throws {
        #expect(ShpindexPositionLocator.isRedundantUpload(try json(), over: try json(anchor: 1234)))
    }

    @Test func equalAnchorsAreRedundantAndDifferentAnchorsAreNot() throws {
        #expect(ShpindexPositionLocator.isRedundantUpload(try json(anchor: 1234), over: try json(anchor: 1234)))
        #expect(!ShpindexPositionLocator.isRedundantUpload(try json(anchor: 1234), over: try json(anchor: 5678)))
    }

    @Test func neitherAnchoredFollowsTheOldRule() throws {
        #expect(ShpindexPositionLocator.isRedundantUpload(try json(), over: try json()))
        #expect(!ShpindexPositionLocator.isRedundantUpload(try json(progression: 0.5), over: try json()))
    }

    @Test func aRealMoveIsPushedWhateverTheAnchors() throws {
        #expect(!ShpindexPositionLocator.isRedundantUpload(try json(progression: 0.6), over: try json(anchor: 1234)))
    }

    @Test func shortBookAtProgressionZeroAndOne() throws {
        let start = try json(progression: 0, position: 1, anchor: 0), bare = try json(progression: 0, position: 1)
        #expect(!ShpindexPositionLocator.isRedundantUpload(start, over: bare))
        #expect(ShpindexPositionLocator.isRedundantUpload(bare, over: start))
        #expect(!ShpindexPositionLocator.isRedundantUpload(try json(progression: 1, position: 1), over: bare))
    }
}

