// Purpose: Task 0180 — reading sessions and status through the real sync cycle
// (`ShpindexInkSyncClient.syncAll`): spec-shaped ops in `POST /v1/sync/push`,
// an offline failure keeps the queue, a replay after a lost response is
// answered `applied` again and leaves nothing behind, and pulled `book_state`
// rows reach the status.

import Foundation
import Testing
@testable import Shpindle

private actor StatsTransport: ShpindexHTTPTransport {
    private(set) var pushBodies: [Data] = []
    var failNextPush = false
    var loseNextResponse = false
    var feed: String?
    /// Session ids answered `retry` (`book_not_found`), for every push.
    var retrySessions: Set<String> = []
    /// Session ids the "server" holds, to answer replays like §24.4.
    private var serverSessions: Set<String> = []
    private(set) var inserts = 0

    func setFailNextPush() { failNextPush = true }
    func setLoseNextResponse() { loseNextResponse = true }
    func setFeed(_ value: String) { feed = value }
    func setRetrySessions(_ ids: Set<String>) { retrySessions = ids }

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        switch request.url.path {
        case "/v1/sync/changes":
            let body = feed ?? #"{"changes":[],"cursor":"i:ep1:tenantA:5","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":5}"#
            feed = nil
            return ShpindexHTTPResponse(statusCode: 200, body: Data(body.utf8))
        case "/v1/team/changes":
            return ShpindexHTTPResponse(statusCode: 200, body: Data(#"{"changes":[],"cursor":"t:1","has_more":false,"head_rev":0}"#.utf8))
        case "/v1/sync/push":
            if failNextPush {
                failNextPush = false
                throw URLError(.notConnectedToInternet)
            }
            let envelope = (try? JSONSerialization.jsonObject(with: request.body ?? Data())) as? [String: Any] ?? [:]
            let ops = envelope["ops"] as? [[String: Any]] ?? []
            pushBodies.append(request.body ?? Data())
            var results: [[String: Any]] = []
            for op in ops {
                var result: [String: Any] = ["op_id": op["op_id"] ?? NSNull(), "status": "applied"]
                if op["type"] as? String == "session", let id = op["id"] as? String, retrySessions.contains(id) {
                    result = ["op_id": op["op_id"] ?? NSNull(), "status": "retry",
                              "error": ["code": "book_not_found"]]
                } else if op["type"] as? String == "session", let id = op["id"] as? String {
                    if serverSessions.insert(id).inserted { inserts += 1 }
                    result["id"] = id
                    result["book_id"] = op["book_id"] ?? "resolved-book"
                } else if op["type"] as? String == "book_state" {
                    // Like the server: a book_state result carries the rev, not the book id.
                    result["rev"] = 77
                    if op["book_id"] == nil { result["book_id"] = "resolved-book" }
                }
                results.append(result)
            }
            if loseNextResponse {
                loseNextResponse = false
                throw URLError(.networkConnectionLost)
            }
            let body = try JSONSerialization.data(withJSONObject: ["results": results, "head_rev": 5])
            return ShpindexHTTPResponse(statusCode: 200, body: body)
        default:
            throw ShpindexSyncError.httpError(statusCode: 404, message: "unrouted")
        }
    }

}

private func sentOps(_ transport: StatsTransport, type: String) async -> [[String: Any]] {
    let bodies = await transport.pushBodies
    return bodies
        .compactMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        .flatMap { ($0["ops"] as? [[String: Any]]) ?? [] }
        .filter { $0["type"] as? String == type }
}

@Suite("Reading stats push through the sync cycle (task 0180)")
struct ReadingStatsPushTests {
    private let baseURL = URL(string: "https://sync.example.test")!
    private let sha = String(repeating: "d", count: 64)
    private var key: String { "epub:\(sha):2048" }
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeClient(_ transport: StatsTransport, stats: ReadingStatsStore) throws -> ShpindexInkSyncClient {
        ShpindexInkSyncClient(
            baseURL: baseURL, bearerToken: "tok", transport: transport,
            store: try PersistenceTestHelper.makePersistence(), readingStats: stats
        )
    }

    private func queue(_ stats: ReadingStatsStore, seconds: Int) async -> ClosedReadingSession {
        let closed = ClosedReadingSession(
            id: UUID(), fingerprintKey: key, startedAt: t0, durationSeconds: seconds,
            startProgression: 0.1, endProgression: 0.2, pages: nil
        )
        let open = OpenReadingSession(
            id: closed.id, book: ReadingSessionBook(fingerprintKey: key, hasRealPages: false),
            startedAt: t0, lastActivity: t0
        )
        await stats.sessionEnded(open, closed: closed)
        return closed
    }

    @Test("Offline: the push fails and the sessions stay; online again they go out once")
    func offlineThenOnline() async throws {
        let transport = StatsTransport()
        let stats = ReadingStatsStore(directory: nil, resolver: FakeReadingStatsResolver())
        let client = try makeClient(transport, stats: stats)
        let a = await queue(stats, seconds: 300)
        let b = await queue(stats, seconds: 420)

        await transport.setFailNextPush()
        await #expect(throws: URLError.self) { try await client.pushReadingStats() }
        #expect(await stats.queuedSessions.count == 2)

        _ = try await client.syncAll()
        #expect(await stats.queuedSessions.isEmpty)
        let ops = await sentOps(transport, type: "session")
        #expect(ops.count == 2)
        #expect(Set(ops.compactMap { $0["id"] as? String }) == [a.id.uuidString.lowercased(), b.id.uuidString.lowercased()])
        let fields = try #require(ops.first?["fields"] as? [String: Any])
        #expect(fields["duration_s"] is NSNumber)
        #expect((ops.first?["book"] as? [String: Any])?["sha256"] as? String == sha)
        #expect(await transport.inserts == 2)

        // Nothing left: a later sync sends no session op.
        _ = try await client.syncAll()
        #expect(await sentOps(transport, type: "session").count == 2)
    }

    @Test("A full batch of sessions answering retry does not block later sessions or status edits (review #9)")
    func retriesDoNotStarve() async throws {
        let transport = StatsTransport()
        let resolver = FakeReadingStatsResolver()
        let stats = ReadingStatsStore(directory: nil, resolver: resolver)
        let client = try makeClient(transport, stats: stats)
        var stuck: Set<String> = []
        for _ in 0..<ReadingStatsStore.maxOpsPerPush {
            stuck.insert(await queue(stats, seconds: 120).id.uuidString.lowercased())
        }
        let later = await queue(stats, seconds: 300)
        await stats.setStatus(.want, fingerprintKey: key, today: "2026-12-13")
        await transport.setRetrySessions(stuck)

        let summary = try await client.pushReadingStats()
        #expect(summary.retry == ReadingStatsStore.maxOpsPerPush)
        #expect(summary.applied == 2)
        #expect(await stats.queuedSessions.count == ReadingStatsStore.maxOpsPerPush)
        #expect(!(await stats.queuedSessions.map(\.session.id).contains(later.id)))
        #expect(await stats.pendingEdits.isEmpty)
        // Each op went once in this cycle.
        #expect(await sentOps(transport, type: "session").count == ReadingStatsStore.maxOpsPerPush + 1)
    }

    @Test("More retrying sessions than one sync sends: the next sync starts where it stopped (review round 2 #9)")
    func rotationAcrossSyncs() async throws {
        let transport = StatsTransport()
        let stats = ReadingStatsStore(directory: nil, resolver: FakeReadingStatsResolver())
        let client = try makeClient(transport, stats: stats)
        let perSync = ReadingStatsStore.maxOpsPerPush * ShpindexInkSyncClient.maxReadingStatsPushRounds
        var ids: [String] = []
        for _ in 0..<(perSync + 1) {
            ids.append(await queue(stats, seconds: 120).id.uuidString.lowercased())
        }
        await transport.setRetrySessions(Set(ids))

        let first = try await client.pushReadingStats()
        #expect(first.retry == perSync)
        let last = try #require(ids.last)
        #expect(!(await sentOps(transport, type: "session").contains { $0["id"] as? String == last }))
        try await client.pushReadingStats()
        #expect(await sentOps(transport, type: "session").contains { $0["id"] as? String == last })
        #expect(Set(await sentOps(transport, type: "session").compactMap { $0["id"] as? String }) == Set(ids))
    }

    @Test("A lost response is replayed with the same op and session id and is counted once")
    func lostResponseReplay() async throws {
        let transport = StatsTransport()
        let stats = ReadingStatsStore(directory: nil, resolver: FakeReadingStatsResolver())
        let client = try makeClient(transport, stats: stats)
        _ = await queue(stats, seconds: 600)

        await transport.setLoseNextResponse()
        await #expect(throws: URLError.self) { try await client.pushReadingStats() }
        #expect(await stats.queuedSessions.count == 1)
        try await client.pushReadingStats()
        #expect(await stats.queuedSessions.isEmpty)

        let ops = await sentOps(transport, type: "session")
        #expect(ops.count == 2)
        #expect(ops[0]["op_id"] as? String == ops[1]["op_id"] as? String)
        #expect(ops[0]["id"] as? String == ops[1]["id"] as? String)
        #expect(await transport.inserts == 1)
    }

    @Test("A status edit pushes as book_state/update and settles; a pulled row updates the status")
    func statusRoundTrip() async throws {
        let transport = StatsTransport()
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "book-7"))
        let stats = ReadingStatsStore(directory: nil, resolver: resolver)
        let client = try makeClient(transport, stats: stats)
        await stats.bookOpened(fingerprintKey: key, today: "2026-12-13")
        _ = try await client.syncAll()
        let op = try #require(await sentOps(transport, type: "book_state").first)
        #expect(op["book_id"] as? String == "book-7")
        #expect(op["fields"] as? [String: String] == ["status": "reading", "started_at": "2026-12-13"])
        #expect(await stats.claimPushOps().isEmpty)
        // Settled, not lost: the status stays, and a change goes on from the new rev.
        #expect(await stats.statusInfo(fingerprintKey: key).status == .reading)
        await stats.setStatus(nil, fingerprintKey: key, today: "2026-12-13")
        let cleared = try #require(await stats.claimPushOps().first)
        #expect(cleared.json == .object([
            "op_id": .string(cleared.opId.uuidString.lowercased()), "type": .string("book_state"),
            "action": .string("update"), "book_id": .string("book-7"), "base_rev": .int(77),
            "fields": .object(["status": .null]),
        ]))
        await stats.statusResult(fingerprintKey: key, opId: cleared.opId, outcome: .retry)
        await stats.setStatus(.reading, fingerprintKey: key, today: "2026-12-13")
        _ = try await client.syncAll()

        await transport.setFeed("""
        {"changes":[{"type":"book_state","id":"book-7","rev":90,"deleted":false,
          "data":{"book_id":"book-7","favorite":false,"status":"finished","started_at":"2026-12-13",
                  "finished_at":"2026-12-20","rating":null,"updated_at":"2026-12-20T10:00:00Z"}}],
         "cursor":"i:ep1:tenantA:90","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":90}
        """)
        _ = try await client.syncAll()
        #expect(await stats.statusInfo(fingerprintKey: key)
                == ReadingStatusInfo(status: .finished, startedAt: "2026-12-13", finishedAt: "2026-12-20"))
    }
}
