// Purpose: Task 0227 — a reply against a real Shpindex (the dev server): user A
// highlights a line and replies to it (a reply is its own highlight with
// `reply_to`); a second device of A pulls the reply with its link, and a teammate
// (user B) sees `reply_to` in the book's team annotations. A deletes the reply
// (tombstone) and the second device drops the link.
// Runs only when the test runner gets credentials through the environment
// (TEST_RUNNER_SHPINDEX_URL, TEST_RUNNER_E2E_A_TOKEN, TEST_RUNNER_E2E_A_USER,
// TEST_RUNNER_E2E_A_PASSWORD, TEST_RUNNER_E2E_B_TOKEN); CI has none and skips.
// Never put credentials in the repo.
//
// The book is `mini-epub3.epub`, uploaded by each user (the server answers
// `exists` after the first run). The second device is a fresh login of A,
// revoked at the end. A replies to their own highlight: the server takes any
// root id, and the teammate feed carries `reply_to` the same way for both.

import CryptoKit
import Foundation
import Testing
@testable import Shpindle

private enum ReplyE2EEnv {
    static let env = ProcessInfo.processInfo.environment
    static var url: URL? { env["SHPINDEX_URL"].flatMap(URL.init(string:)) }
    static var aToken: String? { env["E2E_A_TOKEN"] }
    static var aUser: String? { env["E2E_A_USER"] }
    static var aPassword: String? { env["E2E_A_PASSWORD"] }
    static var bToken: String? { env["E2E_B_TOKEN"] }
    static var available: Bool {
        url != nil && [aToken, aUser, aPassword, bToken].allSatisfy { !($0 ?? "").isEmpty }
    }
}

@Suite("Reply sync — e2e against dev Shpindex (task 0227)", .serialized,
       .enabled(if: ReplyE2EEnv.available, "needs e2e credentials in the environment"))
struct ShpindexAnnotationReplyE2ETests {

    @Test("A reply reaches the user's other device and a teammate's feed with reply_to; its delete clears the link")
    func replyRoundTrip() async throws {
        let server = try #require(ReplyE2EEnv.url)
        let tokenA = try #require(ReplyE2EEnv.aToken)
        let second = try await login(
            server: server, user: try #require(ReplyE2EEnv.aUser),
            password: try #require(ReplyE2EEnv.aPassword))
        do {
            try await roundTrip(server: server, tokenA: tokenA, tokenA2: second.token,
                                tokenB: try #require(ReplyE2EEnv.bToken))
        } catch {
            await revoke(server: server, token: second.token, deviceId: second.deviceId)
            throw error
        }
        await revoke(server: server, token: second.token, deviceId: second.deviceId)
    }

    private func roundTrip(server: URL, tokenA: String, tokenA2: String, tokenB: String) async throws {
        let file = try #require(Bundle.main.url(
            forResource: "mini-epub3", withExtension: "epub", subdirectory: "DebugFixtures"))
        let data = try Data(contentsOf: file)
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let fingerprint = DocumentFingerprint(contentSHA256: sha, fileByteCount: Int64(data.count), format: .epub)
        let bookA = try await ShpindexBookUpload(send: sender(server, tokenA)).run(
            file: file, fingerprint: fingerprint, filename: "mini-epub3.epub", resume: nil, onSession: { _ in })
        let bookB = try await ShpindexBookUpload(send: sender(server, tokenB)).run(
            file: file, fingerprint: fingerprint, filename: "mini-epub3.epub", resume: nil, onSession: { _ in })
        let meA = try #require(ShpindexTeamWire.currentMember(from: try await get(server, tokenA, "/v1/team")),
                               "A's own row in /v1/team")

        let deviceA = try await device(bookA, fingerprint, account: "e2e-a")
        let deviceA2 = try await device(bookA, fingerprint, account: "e2e-a")
        let syncA = ShpindexInkSyncClient(baseURL: server, bearerToken: tokenA, store: deviceA)
        let syncA2 = ShpindexInkSyncClient(baseURL: server, bearerToken: tokenA2, store: deviceA2)
        _ = try await syncA2.syncAll()

        let quote = "e2e 0227 \(UUID().uuidString.prefix(8))"
        let locator = Locator(
            bookFingerprint: fingerprint, href: "chapter1.xhtml", progression: 0.5, totalProgression: 0.25,
            cfi: nil, page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: quote, textContextBefore: "before ", textContextAfter: nil)
        let root = try await deviceA.addHighlight(
            locator: locator, anchor: nil, selectedText: quote, color: "yellow", note: "root note",
            toBookWithKey: fingerprint.canonicalKey)
        let target = try #require(AnnotationReplyTo(userId: meA.id, annotationId: root.highlightId.uuidString))
        let reply = try await deviceA.addReplyHighlight(
            replyTo: target, locator: locator, anchor: nil, selectedText: quote, color: "yellow",
            note: "e2e reply", toBookWithKey: fingerprint.canonicalKey)
        _ = try await syncA.syncAll()

        // A's other device: the reply is its own highlight, linked to the root.
        _ = try await syncA2.syncAll()
        let onA2 = try await deviceA2.fetchHighlights(forBookWithKey: fingerprint.canonicalKey)
        let pulledRoot = try #require(onA2.first { $0.highlightId == root.highlightId }, "root arrived")
        let pulledReply = try #require(onA2.first { $0.highlightId == reply.highlightId }, "reply arrived")
        #expect(pulledRoot.replyTo == nil)
        #expect(pulledReply.replyTo == target)
        #expect(pulledReply.note == "e2e reply")
        #expect(pulledReply.locator.textQuote == quote)

        // Teammate B: the team feed carries reply_to, and the thread assembles.
        let feed = try await ShpindexTeamWire.collectAnnotations { kind, token in
            var query = [URLQueryItem(name: "kind", value: kind), URLQueryItem(name: "limit", value: "100")]
            if let token { query.append(URLQueryItem(name: "page_token", value: token)) }
            let body = try await get(server, tokenB, "/v1/books/\(bookB.id)/team/annotations", query: query)
            return try #require(ShpindexTeamWire.annotations(from: body, fingerprintIsPDF: false))
        }
        let seenRoot = try #require(feed.first { $0.id.lowercased() == root.highlightId.uuidString.lowercased() },
                                    "B sees A's root (A and B share a team)")
        let seenReply = try #require(feed.first { $0.id.lowercased() == reply.highlightId.uuidString.lowercased() },
                                     "B sees A's reply")
        #expect(seenRoot.replyTo == nil)
        #expect(seenReply.replyTo == target)
        let displays = feed.map { TeammateAnnotationDisplay(annotation: $0, member: meA) }
        let items = AnnotationThreads.items(own: [], teammates: displays, me: nil)
        let thread = try #require(AnnotationThreads.thread(containing: .teammate(seenReply.id), in: items))
        #expect(thread.root?.source == .teammate(seenRoot.id))
        #expect(thread.replies.map(\.source) == [.teammate(seenReply.id)])

        // A deletes the reply: the tombstone drops it and its link on the other device.
        try await deviceA.removeHighlight(highlightId: reply.highlightId)
        _ = try await syncA.syncAll()
        _ = try await syncA2.syncAll()
        let left = try await deviceA2.fetchHighlights(forBookWithKey: fingerprint.canonicalKey)
        #expect(!left.contains { $0.highlightId == reply.highlightId })
        #expect(left.contains { $0.highlightId == root.highlightId && $0.replyTo == nil })

        // Clean up the root so reruns start from an empty book.
        try await deviceA.removeHighlight(highlightId: root.highlightId)
        _ = try await syncA.syncAll()
    }

    // MARK: - Helpers

    private func device(
        _ book: ShpindexLibraryBook, _ fingerprint: DocumentFingerprint, account: String
    ) async throws -> PersistenceActor {
        let persistence = PersistenceActor(modelContainer: try PersistenceTestHelper.makeContainer())
        _ = try await persistence.insertBook(BookRecord(
            fingerprintKey: fingerprint.canonicalKey, title: "mini-epub3", author: nil, coverImagePath: nil,
            fingerprint: fingerprint, provenance: PersistenceTestHelper.makeProvenance(), addedAt: Date()))
        #expect(try await persistence.prepareInkSyncAccount(account, reset: false))
        try await persistence.linkShpindexLibraryBook(book, fingerprint: fingerprint, accountKey: account)
        return persistence
    }

    private func get(_ server: URL, _ token: String, _ path: String, query: [URLQueryItem] = []) async throws -> Data {
        var components = try #require(URLComponents(
            url: server.appendingPathComponent(String(path.dropFirst())), resolvingAgainstBaseURL: false))
        if !query.isEmpty { components.queryItems = query }
        let response = try await URLSessionShpindexTransport().send(ShpindexHTTPRequest(
            method: "GET", url: try #require(components.url),
            headers: ["Authorization": "Bearer \(token)", "Accept": "application/json"], body: nil))
        try #require(response.statusCode == 200, "GET \(path) status \(response.statusCode)")
        return response.body
    }

    private func sender(_ server: URL, _ token: String) -> ShpindexBookUpload.Send {
        { method, path, headers, body in
            let base = server.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let url = try #require(URL(string: base + path))
            var all = headers
            all["Authorization"] = "Bearer \(token)"
            all["Accept"] = all["Accept"] ?? "application/json"
            if body != nil, all["Content-Type"] == nil { all["Content-Type"] = "application/json" }
            return try await URLSessionShpindexTransport().send(
                ShpindexHTTPRequest(method: method, url: url, headers: all, body: body))
        }
    }

    private func login(server: URL, user: String, password: String) async throws -> (token: String, deviceId: String) {
        let body = try JSONSerialization.data(withJSONObject: [
            "username": user, "password": password,
            "device": ["id": NSNull(), "name": "shpindle-0227 e2e", "platform": "ios", "client_version": "e2e"],
        ])
        let response = try await URLSessionShpindexTransport().send(ShpindexHTTPRequest(
            method: "POST", url: server.appendingPathComponent("v1/auth/login"),
            headers: ["Content-Type": "application/json", "Accept": "application/json"], body: body))
        try #require(response.statusCode == 200, "login status \(response.statusCode)")
        let object = try #require(try JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        return (try #require(object["token"] as? String), try #require(object["device_id"] as? String))
    }

    private func revoke(server: URL, token: String, deviceId: String) async {
        let url = server.appendingPathComponent("v1/devices/\(deviceId)")
        _ = try? await URLSessionShpindexTransport().send(ShpindexHTTPRequest(
            method: "DELETE", url: url, headers: ["Authorization": "Bearer \(token)"], body: nil))
    }
}
