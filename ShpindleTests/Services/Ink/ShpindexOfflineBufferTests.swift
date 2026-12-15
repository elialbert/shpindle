// Purpose: Task 0218 — what each sync outbox does when Shpindex cannot be reached
// (a request timeout, or no connection at all): the ops stay queued (not dropped,
// not stuck "sent"), the next pass sends them, a buffered position never overwrites
// a newer one from another device (§8, §16.6), an unreachable server fails a cycle
// after one request, and every request carries the short sync timeout.
//
// Reading sessions and status: `ReadingStatsPushTests` (offline keeps the queue).
// Device-library reports and manual intents: `ShpindexDeviceLibraryTests`.

import Foundation
import SwiftData
import Testing
@testable import Shpindle

/// Wraps a fake server; while "offline" it throws `failure` for the chosen paths
/// (all of them, or only pushes: the timeout lands after the pull went through).
actor OfflineSwitchTransport: ShpindexHTTPTransport {
    private let inner: any ShpindexHTTPTransport
    private var failure: URLError.Code?
    private var failingPaths: Set<String>?
    private(set) var paths: [String] = []
    private(set) var failedBodies: [Data] = []

    init(_ inner: any ShpindexHTTPTransport) { self.inner = inner }

    func goOffline(_ code: URLError.Code, onlyPaths: Set<String>? = nil) {
        failure = code
        failingPaths = onlyPaths
    }

    func goOnline() { failure = nil }

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        paths.append(request.url.path)
        if let failure, failingPaths?.contains(request.url.path) ?? true {
            failedBodies.append(request.body ?? Data())
            throw URLError(failure)
        }
        return try await inner.send(request)
    }

    /// Op ids of the given type in the push bodies that failed.
    func failedOpIds(type: String) -> [String] {
        failedBodies.flatMap { body -> [String] in
            let ops = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["ops"] as? [[String: Any]] ?? []
            return ops.filter { $0["type"] as? String == type }.compactMap { $0["op_id"] as? String }
        }
    }
}

/// How the server could not be reached, and which requests failed.
struct OfflineCase: Sendable, CustomTestStringConvertible {
    let code: URLError.Code
    /// Only the push failed (it timed out after the pull worked).
    let pushOnly: Bool
    var testDescription: String { "\(code == .timedOut ? "timeout" : "unreachable")\(pushOnly ? " on push" : "")" }

    static let all: [OfflineCase] = [
        .init(code: .timedOut, pushOnly: true),
        .init(code: .timedOut, pushOnly: false),
        .init(code: .cannotConnectToHost, pushOnly: false),
        .init(code: .notConnectedToInternet, pushOnly: true),
    ]
}

@Suite("Task 0218: sync outboxes while Shpindex is unreachable")
struct ShpindexOfflineBufferTests {
    private let baseURL = URL(string: "https://sync.example.test")!
    private let serverBookId = "6f1c2a8e-0b7d-4f43-9a51-3c0de2b1a218"
    private let sha = String(repeating: "e", count: 64)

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

    private func makeDevice() async throws -> PersistenceActor {
        let persistence = try PersistenceTestHelper.makePersistence()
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

    private func client(_ persistence: PersistenceActor, _ transport: any ShpindexHTTPTransport) -> ShpindexInkSyncClient {
        ShpindexInkSyncClient(baseURL: baseURL, bearerToken: "tok", transport: transport, store: persistence)
    }

    private func offline(_ server: ShpindexAnnotationFakeServer, _ offlineCase: OfflineCase) async -> OfflineSwitchTransport {
        let transport = OfflineSwitchTransport(ShpindexAnnotationDeviceTransport(server: server, device: "phone"))
        await transport.goOffline(offlineCase.code, onlyPaths: offlineCase.pushOnly ? ["/v1/sync/push"] : nil)
        return transport
    }

    private func saveReadiumPosition(_ persistence: PersistenceActor, href: String = "ch5.xhtml") async throws {
        let legacy = Shpindle.Locator(
            bookFingerprint: fingerprint, href: href, progression: 0.55,
            totalProgression: 0.37, cfi: nil, page: nil, charOffsetUTF16: nil,
            charRangeStartUTF16: nil, charRangeEndUTF16: nil, textQuote: nil,
            textContextBefore: nil, textContextAfter: nil
        )
        let envelope = ShpindleLocator(
            fingerprintKey: bookKey, originalFormat: .epub, engine: .readium,
            readiumLocatorJSON: #"{"href":"\#(href)","type":"application/xhtml+xml","locations":{"progression":0.55}}"#,
            legacyLocator: legacy
        )
        try await persistence.saveShpindleLocator(
            bookFingerprintKey: bookKey, shpindleLocator: envelope, legacyLocator: legacy, deviceId: "device-1"
        )
    }

    private func pendingPositions(_ persistence: PersistenceActor) async throws -> Int {
        let store = try #require(persistence as Any as? any ShpindexPositionPersisting)
        return try await store.pendingPositionOpCount()
    }

    private func pushedOpIds(_ server: ShpindexAnnotationFakeServer, type: String) async throws -> [String] {
        let ops = try JSONSerialization.jsonObject(with: Data(try await server.opsJSON(ofType: type))) as? [[String: Any]] ?? []
        return ops.compactMap { $0["op_id"] as? String }
    }

    // MARK: - Positions

    @Test("A buffered position stays queued through a failed pass and goes out on the next", arguments: OfflineCase.all)
    func positionIsKeptAndFlushed(_ offlineCase: OfflineCase) async throws {
        let server = await makeServer()
        let device = try await makeDevice()
        try await saveReadiumPosition(device)
        let transport = await offline(server, offlineCase)

        await #expect(throws: URLError.self) { try await client(device, transport).syncAll() }
        #expect(try await pendingPositions(device) == 1)
        #expect(try await pushedOpIds(server, type: "position").isEmpty)

        await transport.goOnline()
        _ = try await client(device, transport).syncAll()
        let sent = try await pushedOpIds(server, type: "position")
        #expect(sent.count == 1)
        // A request that may have reached the server is retried with the same op id (§16.2).
        let failed = await transport.failedOpIds(type: "position")
        if !failed.isEmpty { #expect(failed == sent) }
        #expect(try await pendingPositions(device) == 0)
    }

    @Test("A position saved after a failed send gets a new op and still goes out")
    func positionEditedAfterFailedSendIsFlushed() async throws {
        let server = await makeServer()
        let device = try await makeDevice()
        try await saveReadiumPosition(device, href: "ch5.xhtml")
        let transport = await offline(server, .init(code: .timedOut, pushOnly: true))
        await #expect(throws: URLError.self) { try await client(device, transport).syncAll() }
        // Reading on while offline: the sent op is never modified, a new one replaces it.
        try await saveReadiumPosition(device, href: "ch6.xhtml")
        #expect(try await pendingPositions(device) == 1)

        await transport.goOnline()
        _ = try await client(device, transport).syncAll()
        let ops = try JSONSerialization.jsonObject(with: Data(try await server.opsJSON(ofType: "position"))) as? [[String: Any]] ?? []
        let href = ((ops.last?["fields"] as? [String: Any])?["locator"] as? [String: Any])?["href"] as? String
        #expect(href == "ch6.xhtml")
        #expect(try await pendingPositions(device) == 0)
    }

    // MARK: - Highlights, notes, bookmarks

    @Test("A buffered highlight stays queued through a failed pass and goes out on the next", arguments: OfflineCase.all)
    func annotationIsKeptAndFlushed(_ offlineCase: OfflineCase) async throws {
        let server = await makeServer()
        let device = try await makeDevice()
        let highlight = try await device.addHighlight(
            locator: Shpindle.Locator(
                bookFingerprint: fingerprint, href: "OEBPS/ch09.xhtml", progression: 0.42, totalProgression: 0.51,
                cfi: nil, page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
                textQuote: "nobody spoke of the war", textContextBefore: "the lamps were lit and ",
                textContextAfter: " again until spring."
            ),
            anchor: .epub(href: "OEBPS/ch09.xhtml", cfi: "", serializedRange: EPUBSerializedRange(
                startContainerPath: "", startOffset: 0, endContainerPath: "", endOffset: 0
            )),
            selectedText: "nobody spoke of the war", color: "yellow", note: "offline note", toBookWithKey: bookKey
        )
        let transport = await offline(server, offlineCase)

        await #expect(throws: URLError.self) { try await client(device, transport).syncAll() }
        #expect(try await device.annotationQueueCounts().pending == 1)
        #expect(await server.row(highlight.highlightId) == nil)

        await transport.goOnline()
        _ = try await client(device, transport).syncAll()
        #expect(await server.row(highlight.highlightId)?.note == "offline note")
        let failed = await transport.failedOpIds(type: "annotation")
        if !failed.isEmpty { #expect(try await pushedOpIds(server, type: "annotation") == failed) }
        #expect(try await device.annotationQueueCounts().pending == 0)
    }

    // MARK: - Ink

    @Test("A buffered ink stroke stays in the outbox through a failed pass and goes out on the next", arguments: OfflineCase.all)
    func inkIsKeptAndFlushed(_ offlineCase: OfflineCase) async throws {
        let server = await makeServer()
        let device = try await makeDevice()
        let ink = InkAnnotationRecord(
            id: UUID(), bookId: serverBookId, bookFingerprintKey: bookKey, fileSha256: sha,
            locator: try InkAnchorBuilder.makeAnchor(href: "chapter.xhtml", progression: 0),
            color: "yellow", opacity: 0.35, width: 0.03,
            strokes: [try InkStroke(flatCoordinates: [1200, 3400, 2400, 3420])],
            layout: try InkLayout(aspectRatio: 0.65, fontSize: 18),
            clientData: nil, rev: 0, deleted: false,
            clientCreatedAt: Date(), createdAt: Date(), updatedAt: Date()
        )
        let op = try await device.saveLocalInkUpsert(ink)
        let transport = await offline(server, offlineCase)

        await #expect(throws: URLError.self) { try await client(device, transport).syncAll() }
        #expect(try await device.fetchPendingInkOutboxOps().map(\.opId) == [op.opId])

        await transport.goOnline()
        _ = try await client(device, transport).syncAll()
        #expect(try await pushedOpIds(server, type: "annotation") == [op.opId.uuidString.lowercased()])
        #expect(try await device.fetchPendingInkOutboxOps().isEmpty)
    }

    // MARK: - Settings (prefs)

    @MainActor
    private func prefsEngine() -> (ShpindexPrefsSync, UserDefaults) {
        let suite = "ShpindexOfflineBufferTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let engine = ShpindexPrefsSync(
            prefsDefaults: defaults, stateDefaults: UserDefaults(suiteName: suite + ".state")!,
            deviceType: .phone, isBookOpen: { false }, observeDefaults: false
        )
        engine.accountDidSignIn("acct")
        return (engine, defaults)
    }

    @Test("A buffered settings edit stays pending through a failed pass, and the pass stops at once", arguments: [
        URLError.Code.timedOut, .cannotConnectToHost, .notConnectedToInternet,
    ])
    @MainActor
    func prefsEditIsKeptAndFlushed(_ code: URLError.Code) async throws {
        let server = ShpindexPrefsFakeServer()
        let transport = OfflineSwitchTransport(ShpindexPrefsFakeTransport(server: server, device: "phone"))
        let http = ShpindexPrefsHTTP(baseURL: baseURL, token: "t", transport: transport)
        let (engine, defaults) = prefsEngine()
        try await engine.syncBeforePull(http)    // first use, online
        defaults.set(ReaderThemeV2.sepia.rawValue, forKey: ReaderSettingsStore.themeKey)
        engine.localDefaultsDidChange()
        #expect(engine.pendingCount == 1)

        await transport.goOffline(code)
        // An unreachable server ends the whole cycle here, instead of the feed pull
        // waiting out a second timeout.
        await #expect(throws: URLError.self) { try await engine.syncBeforePull(http) }
        #expect(engine.pendingCount == 1)
        #expect(await server.value("reader.theme") == nil)

        await transport.goOnline()
        try await engine.syncBeforePull(http)
        #expect(await server.value("reader.theme") == .string("sepia"))
        #expect(engine.pendingCount == 0)
    }

    @Test("An unreachable server fails a full cycle after one request, prefs included")
    @MainActor
    func unreachableCycleSendsOneRequest() async throws {
        let device = try await makeDevice()
        let transport = OfflineSwitchTransport(ShpindexAnnotationDeviceTransport(server: await makeServer(), device: "phone"))
        await transport.goOffline(.timedOut)
        let (engine, _) = prefsEngine()
        let client = ShpindexInkSyncClient(
            baseURL: baseURL, bearerToken: "tok", transport: transport, store: device, prefs: engine
        )
        await #expect(throws: URLError.self) { try await client.syncAll() }
        #expect(await transport.paths.count == 1)
    }

    // MARK: - Ordering (§8, §16.6)

    @Test("A position buffered offline never overwrites a newer one from another device")
    func staleOfflinePositionBecomesAnOffer() async throws {
        let server = PositionRuleServer(bookId: serverBookId, sha: sha)
        await server.otherDeviceMoves(href: "ch3.xhtml", device: "iPad")
        let device = try await makeDevice()
        let transport = OfflineSwitchTransport(PositionRuleTransport(server: server, device: "phone"))
        _ = try await client(device, transport).syncAll()          // adopts the iPad's ch3 (rev 2)
        #expect(try await localHref(device) == "ch3.xhtml")

        // Offline: this phone reads on to ch5; the push times out.
        await transport.goOffline(.timedOut)
        try await saveReadiumPosition(device, href: "ch5.xhtml")
        await #expect(throws: URLError.self) { try await client(device, transport).syncAll() }

        // Meanwhile the iPad moves on to ch9.
        await server.otherDeviceMoves(href: "ch9.xhtml", device: "iPad")

        await transport.goOnline()
        _ = try await client(device, transport).syncAll()
        // The server keeps the iPad's newer position; the phone keeps its own and offers ch9.
        #expect(await server.currentHref == "ch9.xhtml")
        #expect(try await localHref(device) == "ch5.xhtml")
        let offer = try #require(try await device.openPositionOffer(bookFingerprintKey: bookKey))
        #expect(offer.locator.href == "ch9.xhtml")
        #expect(offer.deviceName == "iPad")
        #expect(try await pendingPositions(device) == 0)
    }

    @Test("A position buffered offline wins when nobody else moved since")
    func offlinePositionAppliesWhenUncontested() async throws {
        let server = PositionRuleServer(bookId: serverBookId, sha: sha)
        await server.otherDeviceMoves(href: "ch3.xhtml", device: "iPad")
        let device = try await makeDevice()
        let transport = OfflineSwitchTransport(PositionRuleTransport(server: server, device: "phone"))
        _ = try await client(device, transport).syncAll()

        await transport.goOffline(.cannotConnectToHost)
        try await saveReadiumPosition(device, href: "ch5.xhtml")
        await #expect(throws: URLError.self) { try await client(device, transport).syncAll() }
        await transport.goOnline()
        _ = try await client(device, transport).syncAll()

        #expect(await server.currentHref == "ch5.xhtml")
        #expect(try await device.openPositionOffer(bookFingerprintKey: bookKey) == nil)
    }

    private func localHref(_ persistence: PersistenceActor) async throws -> String? {
        try await persistence.loadShpindleLocator(bookFingerprintKey: bookKey)?.legacyLocator?.href
    }

    // MARK: - Timeout

    @Test("Every sync request carries the one short timeout; uploads get the long one")
    func requestsCarryTheSyncTimeout() throws {
        #expect(ShpindexHTTPTimeout.request <= 15)
        #expect(ShpindexHTTPTimeout.request >= 10)
        let session = URLSessionShpindexTransport.makeSession()
        #expect(session.configuration.timeoutIntervalForRequest == ShpindexHTTPTimeout.request)
        #expect(!session.configuration.waitsForConnectivity)

        let pull = URLSessionShpindexTransport.urlRequest(
            ShpindexHTTPRequest(method: "GET", url: baseURL.appending(path: "/v1/sync/changes"))
        )
        #expect(pull.timeoutInterval == ShpindexHTTPTimeout.request)
        let upload = URLSessionShpindexTransport.urlRequest(
            ShpindexHTTPRequest(method: "PATCH", url: baseURL.appending(path: "/v1/uploads/u-1"),
                                timeout: ShpindexHTTPTimeout.upload)
        )
        #expect(upload.timeoutInterval == ShpindexHTTPTimeout.upload)
    }

    @Test("The unreachable check covers timeouts and missing routes, not server answers")
    func unreachableClassification() {
        for code in [URLError.Code.timedOut, .cannotConnectToHost, .cannotFindHost, .notConnectedToInternet,
                     .networkConnectionLost, .dnsLookupFailed] {
            #expect(URLError(code).isShpindexUnreachable, "\(code)")
        }
        #expect(!URLError(.badServerResponse).isShpindexUnreachable)
        #expect(!ShpindexSyncError.httpError(statusCode: 500, message: "").isShpindexUnreachable)
        #expect(URLError(.timedOut).shpindexLogSummary == "network(timedOut)")
    }
}

// MARK: - A server that applies §8's position rule

/// One book's position with the server rev rules of §8: a push applies when
/// `base_rev` is the current rev or this device wrote last, else `conflict` with
/// the current position as `entity`. The feed returns the position row.
actor PositionRuleServer {
    private let bookId: String
    private let sha: String
    private var headRev: Int64 = 1
    private var rev: Int64 = 0
    private var device = ""
    private(set) var currentHref: String?

    init(bookId: String, sha: String) {
        self.bookId = bookId
        self.sha = sha
    }

    func otherDeviceMoves(href: String, device: String) {
        headRev += 1
        rev = headRev
        self.device = device
        currentHref = href
    }

    private func row() -> [String: Any]? {
        guard let currentHref else { return nil }
        return [
            "type": "position", "id": bookId, "rev": rev, "deleted": false,
            "data": [
                "book_id": bookId,
                "locator": ["href": currentHref, "type": "application/xhtml+xml",
                            "locations": ["progression": 0.2, "totalProgression": 0.5]],
                "file_sha256": sha, "device_id": device, "device_name": device,
                "client_time": "2030-12-01T10:00:00Z", "updated_at": "2030-12-01T10:00:01Z",
            ],
        ]
    }

    func handle(_ request: ShpindexHTTPRequest, device caller: String) throws -> ShpindexHTTPResponse {
        switch request.url.path {
        case "/v1/sync/changes":
            let since = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "cursor" }?.value.flatMap { Int64($0.split(separator: ":").last ?? "") } ?? 0
            let changes = row().flatMap { rev > since ? [$0] : nil } ?? []
            return try json(["changes": changes, "cursor": "i:ep1:tenantA:\(headRev)", "epoch": "ep1",
                             "tenant_id": "tenantA", "has_more": false, "head_rev": headRev])
        case "/v1/team/changes":
            return try json(["changes": [], "cursor": "t:1", "has_more": false, "head_rev": 0])
        case "/v1/sync/push":
            let body = (try JSONSerialization.jsonObject(with: request.body ?? Data())) as? [String: Any] ?? [:]
            var results: [[String: Any]] = []
            for op in body["ops"] as? [[String: Any]] ?? [] {
                let opId = op["op_id"] as? String ?? ""
                guard op["type"] as? String == "position" else {
                    results.append(["op_id": opId, "status": "applied", "rev": headRev])
                    continue
                }
                let base = (op["base_rev"] as? NSNumber)?.int64Value ?? 0
                if base == rev || device == caller || currentHref == nil {
                    headRev += 1
                    rev = headRev
                    device = caller
                    let locator = (op["fields"] as? [String: Any])?["locator"] as? [String: Any]
                    currentHref = locator?["href"] as? String
                    results.append(["op_id": opId, "status": "applied", "rev": rev, "id": bookId, "book_id": bookId])
                } else {
                    results.append(["op_id": opId, "status": "conflict", "rev": rev, "id": bookId,
                                    "entity": row() ?? [:]])
                }
            }
            return try json(["results": results, "head_rev": headRev])
        default:
            return ShpindexHTTPResponse(statusCode: 404)
        }
    }

    private func json(_ object: [String: Any]) throws -> ShpindexHTTPResponse {
        ShpindexHTTPResponse(statusCode: 200, body: try JSONSerialization.data(withJSONObject: object))
    }
}

struct PositionRuleTransport: ShpindexHTTPTransport {
    let server: PositionRuleServer
    let device: String

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        try await server.handle(request, device: device)
    }
}
