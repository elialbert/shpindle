// Purpose: In-process Shpindex server for UI tests (`--shpindex-fixture`), so the
// library sheet can be driven without a network or a real account.
//
// - DEBUG only. Serves the bundled DebugFixtures EPUBs; one listed book has no
//   file, so a batch download always has exactly one failure to show.
//
// @coordinates-with: ShpindleApp.swift, ShpindexLibraryUITests.swift

#if DEBUG
import CryptoKit
import Foundation

struct ShpindexFixtureServer: ShpindexHTTPTransport {
    static let launchArgument = "--shpindex-fixture"

    private struct Book: Sendable {
        let number: Int
        let title: String
        let author: String
        let resource: String?

        var id: String { "00000000-0000-4000-8000-00000000000\(number)" }
        var data: Data {
            resource
                .flatMap { Bundle.main.url(forResource: $0, withExtension: "epub", subdirectory: "DebugFixtures") }
                .flatMap { try? Data(contentsOf: $0) } ?? Data("missing-\(number)".utf8)
        }

        var json: [String: Any] {
            let data = data
            let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return [
                "id": id, "rev": 1, "title": title, "authors": [["name": author]],
                "file": ["sha256": sha, "size": data.count, "fingerprint": "epub:\(sha):\(data.count)"]
            ]
        }
    }

    private static let books = [
        Book(number: 1, title: "A Study in Scarlet", author: "Arthur Conan Doyle", resource: "mini-epub3"),
        Book(number: 2, title: "A Tale of Two Cities", author: "Charles Dickens", resource: "mini-epub2"),
        Book(number: 3, title: "A Room with a View", author: "E. M. Forster", resource: "multi-chapter-epub"),
        Book(number: 4, title: "A Modest Proposal", author: "Jonathan Swift", resource: nil),
        Book(number: 5, title: "Beowulf", author: "Unknown", resource: "mini-rtl")
    ]

    /// A coordinator already pointed at the fixture, with nothing persisted to
    /// the keychain or the app's real defaults.
    @MainActor
    static func coordinator(store: PersistenceActor) -> ShpindexSyncCoordinator {
        let suite = "com.elialbert.shpindle.shpindex-fixture"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        let coordinator = ShpindexSyncCoordinator(
            store: store, defaults: UserDefaults(suiteName: suite) ?? .standard,
            tokens: Tokens(), transport: ShpindexFixtureServer()
        )
        Task {
            await coordinator.signIn(server: "https://fixture.invalid", username: "demo", password: "demo")
            // A simulator reused across runs may hold another account's ink state.
            await coordinator.confirmInkReset()
            // The account change above wipes the update inbox; a seeded inbox is laid again after it.
            if ProcessInfo.processInfo.arguments.contains(TestSeeder.updateCenterArgument) {
                await TestSeeder.seedUpdateCenter(persistence: store)
            }
        }
        return coordinator
    }

    private actor Tokens: ShpindexTokenStoring {
        private var values: [String: String] = [:]
        func token(for key: String) -> String? { values[key] }
        func save(_ token: String, for key: String) { values[key] = token }
        func delete(for key: String) { values[key] = nil }
    }

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        let path = request.url.path
        if path == "/v1/books" {
            let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "q" }?.value ?? ""
            let items = Self.books
                .filter { query.isEmpty || "\($0.title) \($0.author)".localizedCaseInsensitiveContains(query) }
                .map(\.json)
            return try Self.json(["items": items, "next_page_token": NSNull()])
        }
        // Task 0016: a teammate ("sara") who is on the same spot as the start of the book.
        if path == "/v1/team" {
            return try Self.json(["members": [
                ["id": "c809b3b2-637d-499b-aa53-fa9d61a11214", "username": "demo", "initial": "D", "color_slot": 1, "current": true],
                ["id": "b4e8b4e8-0000-4000-8000-000000000001", "username": "sara", "initial": "S", "color_slot": 4, "current": false]
            ]])
        }
        if path.hasSuffix("/team/positions") {
            return try Self.json(["positions": [[
                "user_id": "b4e8b4e8-0000-4000-8000-000000000001",
                "locator": ["href": "chapter1.xhtml", "locations": ["progression": 0.0, "totalProgression": 0.6]],
                "total_progression": 0.6, "updated_at": "2026-12-09T12:00:00Z"
            ]]])
        }
        // Task 0099: teammate sara's read-only highlight and note in chapter 1.
        if path.hasSuffix("/team/annotations") {
            let sara = "b4e8b4e8-0000-4000-8000-000000000001"
            func row(_ id: String, _ kind: String, _ quote: String, _ note: String?, _ progression: Double) -> [String: Any] {
                ["id": id, "user_id": sara, "kind": kind, "color": "yellow", "note": note as Any? ?? NSNull(),
                 "total_progression": progression,
                 "locator": ["href": "OEBPS/chapter1.xhtml", "type": "application/xhtml+xml",
                             "locations": ["progression": progression, "totalProgression": progression, "position": 1],
                             "text": ["highlight": quote]]]
            }
            return try Self.json(["annotations": [
                row("t-hl-1", "highlight", "Lorem ipsum dolor sit amet", nil, 0.2),
                row("t-note-1", "note", "emphasized", "Sara: this reads like a test fixture.", 0.3)
            ], "next_page_token": NSNull()])
        }
        if path.hasPrefix("/v1/books/") {
            guard let book = Self.books.first(where: { path.contains($0.id) }), book.resource != nil else {
                return .init(statusCode: 404, body: Data(#"{"code":"not_found"}"#.utf8))
            }
            let data = book.data
            let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return .init(statusCode: 200, headers: ["ETag": "\"sha256:\(sha)\""], body: data)
        }
        switch path {
        case "/v1/server":
            return try Self.json([
                "name": "Fixture Library", "version": "1.0", "api_versions": ["v1"],
                "sync_protocol": 1, "min_sync_protocol": 1, "limits": [String: Int](), "features": [String]()
            ])
        case "/v1/auth/login":
            return try Self.json([
                "token": "fixture-token", "token_id": "c7633688-93de-41f6-a8dd-fbdbc94cd35e",
                "device_id": "2d732d1f-14aa-49ce-a7cd-e541ed450358",
                "user": ["id": "c809b3b2-637d-499b-aa53-fa9d61a11214", "username": "demo"],
                "scopes": ["sync"]
            ])
        // Task 0190: the fixture account is on the diagnostics allow-list; a report is accepted.
        case "/v1/me":
            return try Self.json(["diagnostics_upload": true])
        case "/v1/diagnostics":
            return try Self.json(["accepted": 1, "duplicate": false])
        case "/v1/sync/changes":
            return try Self.json([
                "changes": [String](), "cursor": "c", "epoch": "e", "tenant_id": "t",
                "has_more": false, "head_rev": 1
            ])
        case "/v1/sync/push":
            return try Self.json(["results": [String](), "head_rev": 1])
        case "/v1/team/changes":
            return try Self.json(["changes": [String](), "cursor": "c", "has_more": false, "head_rev": 1])
        default:
            return .init(statusCode: 204)
        }
    }

    private static func json(_ object: [String: Any]) throws -> ShpindexHTTPResponse {
        .init(statusCode: 200, body: try JSONSerialization.data(withJSONObject: object))
    }
}
#endif
