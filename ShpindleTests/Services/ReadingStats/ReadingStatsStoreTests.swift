// Purpose: Task 0180 — the durable reading-stats store: force-quit recovery of
// the open session, the offline session queue (survives relaunch, replays with
// the same session UUID and fields, never with a reused op id for a changed op),
// result handling, §9 snapshot rules, and the reading-status rules.

import Foundation
import Testing
@testable import Shpindle

actor FakeReadingStatsResolver: ReadingStatsBookResolving {
    var links: [String: ReadingStatsBookLink] = [:]
    var tenant: String? = "tenantA"

    func set(_ key: String, _ link: ReadingStatsBookLink) { links[key] = link }
    func setTenant(_ value: String?) { tenant = value }

    func readingStatsLink(fingerprintKey: String) async -> ReadingStatsBookLink { links[fingerprintKey] ?? .unlinked }
    func readingStatsTenantId() async -> String? { tenant }
}

func readingStatsTempDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("ReadingStatsTests-\(UUID().uuidString)", isDirectory: true)
}

private func object(_ value: ShpindexJSONValue) -> [String: ShpindexJSONValue] {
    if case .object(let dict) = value { return dict }
    return [:]
}

@Suite("Reading stats store (task 0180)")
struct ReadingStatsStoreTests {
    private let sha = String(repeating: "c", count: 64)
    private var key: String { "epub:\(sha):4096" }
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func session(_ seconds: Int = 600, id: UUID = UUID()) -> ClosedReadingSession {
        ClosedReadingSession(
            id: id, fingerprintKey: key, startedAt: t0, durationSeconds: seconds,
            startProgression: 0.25, endProgression: 0.3, pages: nil
        )
    }

    private func open(id: UUID = UUID(), lastActivity: TimeInterval) -> OpenReadingSession {
        OpenReadingSession(
            id: id, book: ReadingSessionBook(fingerprintKey: key, hasRealPages: false),
            startedAt: t0, lastActivity: t0.addingTimeInterval(lastActivity),
            startProgression: 0.4, endProgression: 0.45
        )
    }

    // MARK: - Force-quit recovery

    @Test("A checkpoint left by a force-quit is closed and queued on the next launch")
    func forceQuitRecovery() async throws {
        let directory = readingStatsTempDirectory()
        let resolver = FakeReadingStatsResolver()
        let checkpoint = open(lastActivity: 900)
        do {
            let store = ReadingStatsStore(directory: directory, resolver: resolver)
            await store.saveCheckpoint(checkpoint)
        }
        // "Next launch": a new store over the same file.
        let relaunched = ReadingStatsStore(directory: directory, resolver: resolver)
        let machine = ReadingSessionMachine()
        let recovered = try #require(await relaunched.recoverCheckpoint { machine.recover($0) })
        #expect(recovered.id == checkpoint.id)
        #expect(recovered.durationSeconds == 900)
        #expect(recovered.startProgression == 0.4)
        #expect(await relaunched.checkpoint == nil)
        #expect(await relaunched.queuedSessions.map(\.session.id) == [checkpoint.id])
        #expect(await relaunched.queuedSessions.first?.tenantId == "tenantA")
        // Recovery runs once.
        #expect(await relaunched.recoverCheckpoint { machine.recover($0) } == nil)
        #expect(await relaunched.queuedSessions.count == 1)
    }

    @Test("A too-short checkpoint is cleared, not queued")
    func shortCheckpointDropped() async {
        let store = ReadingStatsStore(directory: readingStatsTempDirectory(), resolver: FakeReadingStatsResolver())
        await store.saveCheckpoint(open(lastActivity: 20))
        let machine = ReadingSessionMachine()
        #expect(await store.recoverCheckpoint { machine.recover($0) } == nil)
        #expect(await store.checkpoint == nil)
        #expect(await store.queuedSessions.isEmpty)
    }

    @Test("A session that ended normally clears its checkpoint and is queued once")
    func endedSessionQueued() async {
        let store = ReadingStatsStore(directory: nil, resolver: FakeReadingStatsResolver())
        let checkpoint = open(lastActivity: 300)
        await store.saveCheckpoint(checkpoint)
        let closed = session(id: checkpoint.id)
        await store.sessionEnded(checkpoint, closed: closed)
        await store.sessionEnded(checkpoint, closed: closed)
        #expect(await store.checkpoint == nil)
        #expect(await store.queuedSessions.count == 1)
    }

    // MARK: - Offline queue replay

    @Test("Queued sessions survive a relaunch and replay with the same UUID, fields and op id")
    func offlineReplay() async throws {
        let directory = readingStatsTempDirectory()
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "book-1"))
        let first = session(600)
        let second = session(900)
        let store = ReadingStatsStore(directory: directory, resolver: resolver)
        await store.sessionEnded(open(id: first.id, lastActivity: 600), closed: first)
        await store.sessionEnded(open(id: second.id, lastActivity: 900), closed: second)

        // Offline: the push is built but the request never answers.
        let attempt1 = await store.claimPushOps(tenantId: "tenantA")
        #expect(attempt1.count == 2)

        // Relaunch, back online.
        let relaunched = ReadingStatsStore(directory: directory, resolver: resolver)
        let attempt2 = await relaunched.claimPushOps(tenantId: "tenantA")
        #expect(attempt2.map(\.opId) == attempt1.map(\.opId))
        for (a, b) in zip(attempt1, attempt2) { #expect(a.json == b.json) }

        let op = object(try #require(attempt2.first).json)
        #expect(Set(op.keys) == ["op_id", "type", "action", "id", "book_id", "fields"])
        #expect(op["type"] == .string("session"))
        #expect(op["action"] == .string("add"))
        #expect(op["id"] == .string(first.id.uuidString.lowercased()))
        #expect(op["book_id"] == .string("book-1"))
        let fields = object(try #require(op["fields"]))
        #expect(Set(fields.keys) == ["client_started_at", "duration_s", "start_progression", "end_progression"])
        #expect(fields["duration_s"] == .int(600))
        #expect(fields["client_started_at"] == .string(ShpindexWireDate.format(t0)))
        #expect(fields["start_progression"] == .double(0.25))

        // Applied (the second one also as a server-side duplicate): both leave the queue.
        for claimed in attempt2 {
            guard case .session(let id) = claimed.target else { continue }
            await relaunched.sessionResult(id, opId: claimed.opId, outcome: .applied)
        }
        #expect(await relaunched.queuedSessions.isEmpty)
        #expect(await relaunched.claimPushOps(tenantId: "tenantA").isEmpty)
    }

    @Test("A retried session keeps its op id; a changed book reference gets a new one, same session id")
    func retryAndRelink() async throws {
        let resolver = FakeReadingStatsResolver()
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        let closed = session()
        await store.sessionEnded(open(id: closed.id, lastActivity: 600), closed: closed)

        // Not uploaded yet: sent by sha256, the server answers retry (book_not_found).
        let bySha = try #require(await store.claimPushOps(tenantId: "tenantA").first)
        #expect(object(bySha.json)["book"] == .object(["sha256": .string(sha)]))
        await store.sessionResult(closed.id, opId: bySha.opId, outcome: .retry)
        let again = try #require(await store.claimPushOps(tenantId: "tenantA").first)
        #expect(again.opId == bySha.opId)
        #expect(again.json == bySha.json)

        // The upload linked it: now by book_id, with a fresh op id (a different op).
        await resolver.set(key, .linked(bookId: "book-9"))
        let byId = try #require(await store.claimPushOps(tenantId: "tenantA").first)
        #expect(byId.opId != bySha.opId)
        #expect(object(byId.json)["id"] == object(bySha.json)["id"])
        #expect(object(byId.json)["fields"] == object(bySha.json)["fields"])
        #expect(object(byId.json)["book_id"] == .string("book-9"))
    }

    @Test("Rejected (session_id_reused) and gone sessions leave the queue")
    func permanentFailuresDrop() async throws {
        let store = ReadingStatsStore(directory: nil, resolver: FakeReadingStatsResolver())
        let a = session(), b = session()
        await store.sessionEnded(open(id: a.id, lastActivity: 600), closed: a)
        await store.sessionEnded(open(id: b.id, lastActivity: 600), closed: b)
        let ops = await store.claimPushOps(tenantId: "tenantA")
        await store.sessionResult(a.id, opId: ops[0].opId, outcome: .dropped("session_id_reused"))
        await store.sessionResult(b.id, opId: ops[1].opId, outcome: .dropped("gone"))
        #expect(await store.queuedSessions.isEmpty)
    }

    @Test("Sessions on a purged book are dropped; after a tenant change, unlinked books' sessions too")
    func purgedAndEvicted() async throws {
        let resolver = FakeReadingStatsResolver()
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        let a = session()
        await store.sessionEnded(open(id: a.id, lastActivity: 600), closed: a)
        await resolver.set(key, .purged)
        #expect(await store.claimPushOps(tenantId: "tenantA").isEmpty)
        #expect(await store.queuedSessions.isEmpty)

        await resolver.set(key, .unlinked)
        let b = session()
        await store.sessionEnded(open(id: b.id, lastActivity: 600), closed: b)
        // The device moved to tenant B and the book was not in its snapshot.
        #expect(await store.claimPushOps(tenantId: "tenantB").isEmpty)
        #expect(await store.queuedSessions.isEmpty)

        let c = session()
        await store.sessionEnded(open(id: c.id, lastActivity: 600), closed: c)
        await resolver.set(key, .linked(bookId: "book-in-B"))
        #expect(await store.claimPushOps(tenantId: "tenantB").count == 1)
    }

    @Test("After an epoch change queued sessions go out with fresh op ids, same UUID")
    func epochChangeFreshOpIds() async throws {
        let store = ReadingStatsStore(directory: nil, resolver: FakeReadingStatsResolver())
        let a = session()
        await store.sessionEnded(open(id: a.id, lastActivity: 600), closed: a)
        let before = try #require(await store.claimPushOps(tenantId: "tenantA").first)
        await store.applySnapshot([], freshOpIds: false)
        #expect(try #require(await store.claimPushOps(tenantId: "tenantA").first).opId == before.opId)
        await store.applySnapshot([], freshOpIds: true)
        let after = try #require(await store.claimPushOps(tenantId: "tenantA").first)
        #expect(after.opId != before.opId)
        #expect(object(after.json)["id"] == object(before.json)["id"])
    }

    // MARK: - Reading status

    @Test("First open sets reading and today's start date; a finished book stays finished")
    func firstOpen() async throws {
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "book-1"))
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        let info = await store.bookOpened(fingerprintKey: key, today: "2026-12-13")
        #expect(info == ReadingStatusInfo(status: .reading, startedAt: "2026-12-13"))
        // A second open changes nothing.
        #expect(await store.bookOpened(fingerprintKey: key, today: "2026-12-14").startedAt == "2026-12-13")

        let op = object(try #require(await store.claimPushOps(tenantId: "tenantA").first).json)
        #expect(op["type"] == .string("book_state"))
        #expect(op["action"] == .string("update"))
        #expect(op["book_id"] == .string("book-1"))
        #expect(op["base_rev"] == .int(0))
        #expect(op["fields"] == .object(["status": .string("reading"), "started_at": .string("2026-12-13")]))

        let other = ReadingStatsStore(directory: nil, resolver: resolver)
        await other.applyFeed([ReadingStatsBookStateRow(bookId: "book-1", rev: 7, deleted: false, status: .finished,
                                                        startedAt: "2026-11-01", finishedAt: "2026-11-20")])
        let kept = await other.bookOpened(fingerprintKey: key, today: "2026-12-13")
        #expect(kept.status == .finished)
        #expect(await other.claimPushOps(tenantId: "tenantA").isEmpty)
    }

    @Test("A want-to-read book becomes reading on first open")
    func wantBecomesReading() async {
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "book-1"))
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        await store.applyFeed([ReadingStatsBookStateRow(bookId: "book-1", rev: 3, deleted: false, status: .want)])
        #expect(await store.bookOpened(fingerprintKey: key, today: "2026-12-13").status == .reading)
    }

    @Test("Marking finished stamps today; the picker's explicit none sends null")
    func pickerRules() async throws {
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "book-1"))
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        await store.applyFeed([ReadingStatsBookStateRow(bookId: "book-1", rev: 5, deleted: false, status: .reading,
                                                        startedAt: "2026-12-01")])
        let finished = await store.setStatus(.finished, fingerprintKey: key, today: "2026-12-13")
        #expect(finished == ReadingStatusInfo(status: .finished, startedAt: "2026-12-01", finishedAt: "2026-12-13"))
        let op = object(try #require(await store.claimPushOps(tenantId: "tenantA").first).json)
        #expect(op["base_rev"] == .int(5))
        #expect(op["fields"] == .object(["status": .string("finished"), "finished_at": .string("2026-12-13")]))

        // Edited again while the first op is in flight: a new op with every pending field.
        let cleared = await store.setStatus(nil, fingerprintKey: key, today: "2026-12-13")
        #expect(cleared.status == nil)
        let next = object(try #require(await store.claimPushOps(tenantId: "tenantA").first).json)
        #expect(next["op_id"] != op["op_id"])
        #expect(next["fields"] == .object(["status": .null, "finished_at": .string("2026-12-13")]))
    }

    @Test("Applied status ops settle into the server state; conflicts adopt the server entity")
    func statusResults() async throws {
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "book-1"))
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        await store.setStatus(.dnf, fingerprintKey: key, today: "2026-12-13")
        let sent = try #require(await store.claimPushOps(tenantId: "tenantA").first)
        await store.statusResult(fingerprintKey: key, opId: sent.opId, outcome: .applied(bookId: "book-1", rev: 12, row: nil))
        #expect(await store.statusInfo(fingerprintKey: key).status == .dnf)
        #expect(await store.claimPushOps(tenantId: "tenantA").isEmpty)

        await store.setStatus(.reading, fingerprintKey: key, today: "2026-12-14")
        let second = try #require(await store.claimPushOps(tenantId: "tenantA").first)
        #expect(object(second.json)["base_rev"] == .int(12))
        let server = ReadingStatsBookStateRow(bookId: "book-1", rev: 15, deleted: false, status: .finished,
                                              startedAt: "2026-10-01", finishedAt: "2026-12-10")
        await store.statusResult(fingerprintKey: key, opId: second.opId, outcome: .conflict(row: server))
        #expect(await store.statusInfo(fingerprintKey: key)
                == ReadingStatusInfo(status: .finished, startedAt: "2026-10-01", finishedAt: "2026-12-10"))
    }

    @Test("A status set on a book not yet uploaded goes by sha256 and is kept on retry")
    func statusOnUnlinkedBook() async throws {
        let store = ReadingStatsStore(directory: nil, resolver: FakeReadingStatsResolver())
        await store.setStatus(.want, fingerprintKey: key, today: "2026-12-13")
        let op = try #require(await store.claimPushOps(tenantId: "tenantA").first)
        #expect(object(op.json)["book"] == .object(["sha256": .string(sha)]))
        await store.statusResult(fingerprintKey: key, opId: op.opId, outcome: .retry)
        #expect(await store.statusInfo(fingerprintKey: key).status == .want)
        #expect(await store.claimPushOps(tenantId: "tenantA").count == 1)
    }

    @Test("Feed book_state rows parse, and a tombstone clears the state")
    func feedParsing() async throws {
        let json = """
        {"changes":[
          {"type":"book_state","id":"book-1","rev":1041,"deleted":false,
           "data":{"book_id":"book-1","favorite":true,"status":"finished","started_at":"2026-11-02",
                   "finished_at":"2026-11-16","rating":4.5,"updated_at":"2026-12-04T09:13:02Z"}},
          {"type":"book_state","id":"book-2","rev":1042,"deleted":false,"data":{"status":"bogus","started_at":"2026-13-40"}},
          {"type":"book","id":"book-3","rev":1043,"deleted":false,"data":{}}
        ],"cursor":"c","epoch":"e","tenant_id":"t","has_more":false,"head_rev":1043}
        """
        let page = try JSONDecoder().decode(ShpindexSyncChangesResponse.self, from: Data(json.utf8))
        let rows = page.changes.compactMap { $0.toReadingStatsBookState() }
        #expect(rows.count == 2)
        #expect(rows[0] == ReadingStatsBookStateRow(bookId: "book-1", rev: 1041, deleted: false, status: .finished,
                                                    startedAt: "2026-11-02", finishedAt: "2026-11-16"))
        #expect(rows[1].status == nil && rows[1].startedAt == nil)

        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "book-1"))
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        await store.applyFeed(rows)
        #expect(await store.statusInfo(fingerprintKey: key).status == .finished)
        // An older row never overwrites a newer one.
        await store.applyFeed([ReadingStatsBookStateRow(bookId: "book-1", rev: 900, deleted: false, status: .want)])
        #expect(await store.statusInfo(fingerprintKey: key).status == .finished)
        await store.applyFeed([ReadingStatsBookStateRow(bookId: "book-1", rev: 1100, deleted: true)])
        #expect(await store.statusInfo(fingerprintKey: key).status == nil)
    }

    @Test("Local dates are YYYY-MM-DD")
    func dates() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        // 2026-12-13T07:00Z is still the 12th in Los Angeles.
        let date = ISO8601DateFormatter().date(from: "2026-12-13T07:00:00Z")!
        #expect(ReadingStatusDate.string(from: date, calendar: calendar) == "2026-12-12")
        #expect(ReadingStatusDate.isValid("2026-02-28"))
        #expect(!ReadingStatusDate.isValid("2026-02-30"))
        #expect(!ReadingStatusDate.isValid("1899-12-31"))
    }
}
