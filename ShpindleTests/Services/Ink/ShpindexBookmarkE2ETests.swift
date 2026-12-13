// Purpose: Task 0182 — a reader-button bookmark round trip against a real
// Shpindex (the dev server): device A saves it (kind bookmark, with its place
// and title) and pushes; a second device of the same user pulls it with the
// same fields; A deletes it (tombstone) and the second device loses it.
// Runs only when the test runner gets credentials through the environment
// (TEST_RUNNER_SHPINDEX_URL, TEST_RUNNER_E2E_A_TOKEN, TEST_RUNNER_E2E_A_USER,
// TEST_RUNNER_E2E_A_PASSWORD); CI has none and skips. Never put credentials
// in the repo.
//
// The book is `mini-epub3.epub`, uploaded as user A (the server answers
// `exists` after the first run). The second device is a fresh login of A,
// revoked at the end.

import CryptoKit
import Foundation
import Testing
@testable import Shpindle

private enum BookmarkE2EEnv {
    static let env = ProcessInfo.processInfo.environment
    static var url: URL? { env["SHPINDEX_URL"].flatMap(URL.init(string:)) }
    static var aToken: String? { env["E2E_A_TOKEN"] }
    static var aUser: String? { env["E2E_A_USER"] }
    static var aPassword: String? { env["E2E_A_PASSWORD"] }
    static var available: Bool {
        url != nil && [aToken, aUser, aPassword].allSatisfy { !($0 ?? "").isEmpty }
    }
}

@Suite("Bookmark sync — e2e against dev Shpindex (task 0182)", .serialized,
       .enabled(if: BookmarkE2EEnv.available, "needs e2e credentials in the environment"))
struct ShpindexBookmarkE2ETests {

    @Test("A bookmark from the reader button reaches the user's other device, and its delete does too")
    func bookmarkRoundTrip() async throws {
        let server = try #require(BookmarkE2EEnv.url)
        let tokenA = try #require(BookmarkE2EEnv.aToken)
        let second = try await login(
            server: server, user: try #require(BookmarkE2EEnv.aUser),
            password: try #require(BookmarkE2EEnv.aPassword))
        do {
            try await roundTrip(server: server, tokenA: tokenA, tokenB: second.token)
        } catch {
            await revoke(server: server, token: second.token, deviceId: second.deviceId)
            throw error
        }
        await revoke(server: server, token: second.token, deviceId: second.deviceId)
    }

    private func roundTrip(server: URL, tokenA: String, tokenB: String) async throws {
        let file = try #require(Bundle.main.url(
            forResource: "mini-epub3", withExtension: "epub", subdirectory: "DebugFixtures"))
        let data = try Data(contentsOf: file)
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let fingerprint = DocumentFingerprint(contentSHA256: sha, fileByteCount: Int64(data.count), format: .epub)
        let book = try await ShpindexBookUpload(send: sender(server, tokenA)).run(
            file: file, fingerprint: fingerprint, filename: "mini-epub3.epub", resume: nil, onSession: { _ in })

        let deviceA = try await device(book, fingerprint, account: "e2e-a")
        let deviceB = try await device(book, fingerprint, account: "e2e-a")
        let syncA = ShpindexInkSyncClient(baseURL: server, bearerToken: tokenA, store: deviceA)
        let syncB = ShpindexInkSyncClient(baseURL: server, bearerToken: tokenB, store: deviceB)
        _ = try await syncB.syncAll()  // B is caught up before A saves

        let quote = "e2e 0182 \(UUID().uuidString.prefix(8))"
        let saved = Locator(
            bookFingerprint: fingerprint, href: "chapter1.xhtml", progression: 0.5, totalProgression: 0.25,
            cfi: nil, page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: quote, textContextBefore: "the words before ", textContextAfter: nil)
        let bookmark = try await deviceA.addBookmark(
            locator: saved, title: "Chapter One", toBookWithKey: fingerprint.canonicalKey)
        _ = try await syncA.syncAll()
        let pulled = try await syncB.syncAll()
        #expect(pulled.pull.annotations.bookmarks >= 1)

        let onB = try #require(
            try await deviceB.fetchBookmarks(forBookWithKey: fingerprint.canonicalKey)
                .first { $0.bookmarkId == bookmark.bookmarkId },
            "the bookmark arrived on the second device")
        #expect(onB.title == "Chapter One")
        #expect(onB.locator.textQuote == quote)
        #expect(onB.locator.textContextBefore == "the words before ")
        #expect(onB.locator.progression == 0.5)
        #expect(onB.locator.epubResourceHref?.hasSuffix("chapter1.xhtml") == true)

        try await deviceA.removeBookmark(bookmarkId: bookmark.bookmarkId)
        _ = try await syncA.syncAll()
        _ = try await syncB.syncAll()
        let left = try await deviceB.fetchBookmarks(forBookWithKey: fingerprint.canonicalKey)
        #expect(!left.contains { $0.bookmarkId == bookmark.bookmarkId }, "the tombstone removed it")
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
            "device": ["id": NSNull(), "name": "shpindle-0182 e2e", "platform": "ios", "client_version": "e2e"],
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
