// Purpose: Task 0180 — reading sessions and status against a real Shpindex (the
// dev server, §24). Runs only when the test runner gets credentials through the
// environment (TEST_RUNNER_SHPINDEX_URL, TEST_RUNNER_E2E_A_TOKEN); CI has none and
// skips. Never put credentials in the repo.
//
// Scenario: push two sessions through the app's push path, one of them a second
// time after a lost response; `GET /v1/sessions` lists each once with the
// duration and progressions sent. Then set a reading status and read it back
// from `GET /v1/books/{id}`; the book's exact original status and dates are
// restored afterwards with `PATCH /v1/books/{id}`, also when a step fails.

import Foundation
import Testing
@testable import Shpindle

private enum SessionsE2EEnv {
    static let env = ProcessInfo.processInfo.environment
    static var url: URL? { env["SHPINDEX_URL"].flatMap(URL.init(string:)) }
    static var token: String? { env["E2E_A_TOKEN"] }
    static var available: Bool { url != nil && !(token ?? "").isEmpty }
}

/// The real network, with the next push response dropped after the server has it.
private actor LossyTransport: ShpindexHTTPTransport {
    private let inner = URLSessionShpindexTransport()
    private var dropNextPush = false
    func dropNextPushResponse() { dropNextPush = true }

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        let response = try await inner.send(request)
        if request.url.path.hasSuffix("/v1/sync/push"), dropNextPush {
            dropNextPush = false
            throw URLError(.networkConnectionLost)
        }
        return response
    }
}

private func get(_ server: URL, _ token: String, _ pathAndQuery: String) async throws -> [String: Any] {
    let url = try #require(URL(string: server.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + pathAndQuery))
    let response = try await URLSessionShpindexTransport().send(ShpindexHTTPRequest(
        method: "GET", url: url, headers: ["Authorization": "Bearer \(token)", "Accept": "application/json"]
    ))
    try #require(response.statusCode == 200, "GET \(url.path) → \(response.statusCode)")
    return try #require(try JSONSerialization.jsonObject(with: response.body) as? [String: Any])
}

private func restore(_ fields: [String: Any], server: URL, token: String, bookId: String) async throws {
    let url = try #require(URL(string: server.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/v1/books/\(bookId)"))
    let response = try await URLSessionShpindexTransport().send(ShpindexHTTPRequest(
        method: "PATCH", url: url,
        headers: ["Authorization": "Bearer \(token)", "Content-Type": "application/json"],
        body: try JSONSerialization.data(withJSONObject: fields)
    ))
    try #require(response.statusCode == 200, "PATCH restore → \(response.statusCode)")
}

@Suite("Reading sessions e2e against shpindex dev (task 0180)", .enabled(if: SessionsE2EEnv.available))
struct ReadingSessionsE2ETests {
    @Test("Sessions push once each (a replay included) and reading status round-trips")
    func sessionsAndStatus() async throws {
        let server = try #require(SessionsE2EEnv.url)
        let token = try #require(SessionsE2EEnv.token)

        // A book in e2e-a's library.
        let page = try await get(server, token, "/v1/books?limit=1")
        let book = try #require((page["items"] as? [[String: Any]])?.first, "e2e-a needs at least one book")
        let bookId = try #require(book["id"] as? String)
        let key = "epub:\(String(repeating: "0", count: 64)):1"
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: bookId))

        let stats = ReadingStatsStore(directory: nil, resolver: resolver)
        let transport = LossyTransport()
        let client = ShpindexInkSyncClient(
            baseURL: server, bearerToken: token, transport: transport,
            store: try PersistenceTestHelper.makePersistence(), readingStats: stats
        )

        // As in a sync cycle, the pull comes first: it records the epoch the push must carry.
        try await client.pullChanges()

        // Whole seconds, a minute apart, in the recent past.
        let start = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 3600).rounded(.down))
        let sessions = [
            ClosedReadingSession(id: UUID(), fingerprintKey: key, startedAt: start, durationSeconds: 620,
                                 startProgression: 0.125, endProgression: 0.25, pages: nil),
            ClosedReadingSession(id: UUID(), fingerprintKey: key, startedAt: start.addingTimeInterval(60),
                                 durationSeconds: 95, startProgression: 0.25, endProgression: 0.5, pages: 3),
        ]
        for session in sessions {
            let open = OpenReadingSession(
                id: session.id, book: ReadingSessionBook(fingerprintKey: key, hasRealPages: false),
                startedAt: session.startedAt, lastActivity: session.startedAt
            )
            await stats.sessionEnded(open, closed: session)
        }

        // The server stores them but the response is lost; the retry replays the same ops.
        await transport.dropNextPushResponse()
        await #expect(throws: URLError.self) { try await client.pushReadingStats() }
        #expect(await stats.queuedSessions.count == 2)
        let summary = try await client.pushReadingStats()
        #expect(summary.applied == 2)
        #expect(await stats.queuedSessions.isEmpty)

        // A third push of the same sessions with fresh op ids (§9 rebuild): applied again, no duplicate.
        for session in sessions {
            let open = OpenReadingSession(
                id: session.id, book: ReadingSessionBook(fingerprintKey: key, hasRealPages: false),
                startedAt: session.startedAt, lastActivity: session.startedAt
            )
            await stats.sessionEnded(open, closed: session)
        }
        #expect(try await client.pushReadingStats().applied == 2)

        let from = ShpindexWireDate.format(start.addingTimeInterval(-1))
        let to = ShpindexWireDate.format(start.addingTimeInterval(120))
        let listed = try await get(server, token, "/v1/sessions?from=\(from)&to=\(to)&book_id=\(bookId)&limit=500")
        let rows = try #require(listed["sessions"] as? [[String: Any]])
        for session in sessions {
            let id = session.id.uuidString.lowercased()
            let matches = rows.filter { $0["id"] as? String == id }
            #expect(matches.count == 1, "session \(id) listed \(matches.count) times")
            let row = try #require(matches.first)
            #expect((row["duration_s"] as? NSNumber)?.intValue == session.durationSeconds)
            #expect((row["start_progression"] as? NSNumber)?.doubleValue == session.startProgression)
            #expect((row["end_progression"] as? NSNumber)?.doubleValue == session.endProgression)
            #expect(row["book_id"] as? String == bookId)
            #expect(ShpindexWireDate.parse(row["client_started_at"] as? String) == session.startedAt)
        }
        let second = try #require(rows.first { $0["id"] as? String == sessions[1].id.uuidString.lowercased() })
        #expect((second["pages"] as? NSNumber)?.doubleValue == 3)

        // Reading status: set, push, read back. The book's exact original fields
        // are put back afterwards, also when a step throws.
        let before = try await get(server, token, "/v1/books/\(bookId)")
        var original: [String: Any] = [:]
        for field in ["status", "started_at", "finished_at"] { original[field] = before[field] ?? NSNull() }
        do {
            try await statusRoundTrip(stats: stats, client: client, key: key, server: server, token: token,
                                      bookId: bookId, previous: before["status"] as? String)
        } catch {
            try await restore(original, server: server, token: token, bookId: bookId)
            throw error
        }
        try await restore(original, server: server, token: token, bookId: bookId)
        let restored = try await get(server, token, "/v1/books/\(bookId)")
        for field in ["status", "started_at", "finished_at"] {
            #expect(String(describing: restored[field] ?? NSNull()) == String(describing: original[field] ?? NSNull()),
                    "\(field) restored")
        }
    }

    private func statusRoundTrip(
        stats: ReadingStatsStore, client: ShpindexInkSyncClient, key: String,
        server: URL, token: String, bookId: String, previous: String?
    ) async throws {
        let target: ReadingStatus = previous == ReadingStatus.dnf.rawValue ? .want : .dnf
        await stats.setStatus(target, fingerprintKey: key, today: ReadingStatusDate.string(from: Date()))
        try await client.pushReadingStats()
        let after = try await get(server, token, "/v1/books/\(bookId)")
        #expect(after["status"] as? String == target.rawValue)

        // Clearing sends an explicit null.
        await stats.setStatus(nil, fingerprintKey: key, today: ReadingStatusDate.string(from: Date()))
        #expect(try await client.pushReadingStats().applied == 1)
        let cleared = try await get(server, token, "/v1/books/\(bookId)")
        #expect(cleared["status"] is NSNull)
    }
}
