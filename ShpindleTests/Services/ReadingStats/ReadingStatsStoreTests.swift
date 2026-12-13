// Purpose: Task 0180 — the durable reading-stats store: force-quit recovery of
// the open session, the offline session queue (survives relaunch, replays with
// the same session UUID and fields, never with a reused op id for a changed op),
// result handling, §9 snapshot rules, and the reading-status rules.

import Foundation
import Testing
@testable import Shpindle

actor FakeReadingStatsResolver: ReadingStatsBookResolving {
    var links: [String: ReadingStatsBookLink] = [:]
    /// The sync store's owner, tenant and epoch (first pull done by default).
    var account: String?
    var tenant: String? = "tenantA"
    var epoch: String? = "ep1"
    /// Keys left out of the answer, as if added after the read.
    var unread: Set<String> = []

    func set(_ key: String, _ link: ReadingStatsBookLink) { links[key] = link }
    func setContext(account: String? = nil, tenant: String?, epoch: String?) {
        self.account = account
        self.tenant = tenant
        self.epoch = epoch
    }
    func setUnread(_ keys: Set<String>) { unread = keys }

    func readingStatsContext(fingerprintKeys: Set<String>) async -> ReadingStatsContext {
        var context = ReadingStatsContext(account: account, tenant: tenant, epoch: epoch)
        for key in fingerprintKeys where !unread.contains(key) { context.links[key] = links[key] ?? .unlinked }
        return context
    }

    func readingStatsFingerprintKey(bookId: String) async -> String? {
        links.first { $0.value == .linked(bookId: bookId) }?.key
    }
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
            let store = ReadingStatsStore(directory: directory, resolver: resolver, account: "acct-a")
            await store.saveCheckpoint(checkpoint)
        }
        // "Next launch": a new store over the same file.
        let relaunched = ReadingStatsStore(directory: directory, resolver: resolver, account: "acct-a")
        let machine = ReadingSessionMachine()
        let recovered = try #require(await relaunched.recoverCheckpoint { machine.recover($0) })
        #expect(recovered.id == checkpoint.id)
        #expect(recovered.durationSeconds == 900)
        #expect(recovered.startProgression == 0.4)
        #expect(await relaunched.checkpoint == nil)
        #expect(await relaunched.queuedSessions.map(\.session.id) == [checkpoint.id])
        // Recovery runs once.
        #expect(await relaunched.recoverCheckpoint { machine.recover($0) } == nil)
        #expect(await relaunched.queuedSessions.count == 1)
    }

    @Test("A too-short checkpoint is cleared, not queued")
    func shortCheckpointDropped() async {
        let store = ReadingStatsStore(directory: readingStatsTempDirectory(), resolver: FakeReadingStatsResolver(), account: "acct-a")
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
        let store = ReadingStatsStore(directory: directory, resolver: resolver, account: "acct-a")
        await store.sessionEnded(open(id: first.id, lastActivity: 600), closed: first)
        await store.sessionEnded(open(id: second.id, lastActivity: 900), closed: second)

        // Offline: the push is built but the request never answers.
        let attempt1 = await store.claimPushOps()
        #expect(attempt1.count == 2)

        // Relaunch, back online.
        let relaunched = ReadingStatsStore(directory: directory, resolver: resolver, account: "acct-a")
        let attempt2 = await relaunched.claimPushOps()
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
        #expect(await relaunched.claimPushOps().isEmpty)
    }

    @Test("A sent session is frozen: a retry, and a later book link, replay the same op (review #2)")
    func retryAndRelink() async throws {
        let resolver = FakeReadingStatsResolver()
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        let closed = session()
        await store.sessionEnded(open(id: closed.id, lastActivity: 600), closed: closed)

        // Not uploaded yet: sent by sha256, the server answers retry (book_not_found).
        let bySha = try #require(await store.claimPushOps().first)
        #expect(object(bySha.json)["book"] == .object(["sha256": .string(sha)]))
        await store.sessionResult(closed.id, opId: bySha.opId, outcome: .retry)
        let again = try #require(await store.claimPushOps().first)
        #expect(again.opId == bySha.opId)
        #expect(again.json == bySha.json)

        // The upload (or a pruned resync) linked it: the sent op is still replayed
        // unchanged (§24.4: each queued operation keeps its original op_id and
        // payload); the server resolves the sha256 in the tenant.
        await resolver.set(key, .linked(bookId: "book-9"))
        let afterLink = try #require(await store.claimPushOps().first)
        #expect(afterLink.opId == bySha.opId)
        #expect(afterLink.json == bySha.json)
    }

    @Test("A session first sent after its book is linked goes by book_id")
    func linkedGoesById() async throws {
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "book-9"))
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        let closed = session()
        await store.sessionEnded(open(id: closed.id, lastActivity: 600), closed: closed)
        let op = try #require(await store.claimPushOps().first)
        #expect(object(op.json)["book_id"] == .string("book-9"))
    }

    @Test("Rejected (session_id_reused) and gone sessions leave the queue")
    func permanentFailuresDrop() async throws {
        let store = ReadingStatsStore(directory: nil, resolver: FakeReadingStatsResolver())
        let a = session(), b = session()
        await store.sessionEnded(open(id: a.id, lastActivity: 600), closed: a)
        await store.sessionEnded(open(id: b.id, lastActivity: 600), closed: b)
        let ops = await store.claimPushOps()
        await store.sessionResult(a.id, opId: ops[0].opId, outcome: .dropped("session_id_reused"))
        await store.sessionResult(b.id, opId: ops[1].opId, outcome: .dropped("gone"))
        #expect(await store.queuedSessions.isEmpty)
    }

    @Test("Sessions on a purged book are dropped")
    func purgedDropped() async throws {
        let resolver = FakeReadingStatsResolver()
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        let a = session()
        await store.sessionEnded(open(id: a.id, lastActivity: 600), closed: a)
        await resolver.set(key, .purged)
        #expect(await store.claimPushOps().isEmpty)
        #expect(await store.queuedSessions.isEmpty)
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

        let op = object(try #require(await store.claimPushOps().first).json)
        #expect(op["type"] == .string("book_state"))
        #expect(op["action"] == .string("update"))
        #expect(op["book_id"] == .string("book-1"))
        #expect(op["base_rev"] == .int(0))
        #expect(op["fields"] == .object(["status": .string("reading"), "started_at": .string("2026-12-13")]))

        let other = ReadingStatsStore(directory: nil, resolver: resolver)
        try await other.applyFeed([ReadingStatsBookStateRow(bookId: "book-1", rev: 7, deleted: false, status: .finished,
                                                        startedAt: "2026-11-01", finishedAt: "2026-11-20")])
        let kept = await other.bookOpened(fingerprintKey: key, today: "2026-12-13")
        #expect(kept.status == .finished)
        #expect(await other.claimPushOps().isEmpty)
    }

    @Test("A want-to-read book becomes reading on first open")
    func wantBecomesReading() async throws {
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "book-1"))
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        try await store.applyFeed([ReadingStatsBookStateRow(bookId: "book-1", rev: 3, deleted: false, status: .want)])
        #expect(await store.bookOpened(fingerprintKey: key, today: "2026-12-13").status == .reading)
    }

    @Test("Marking finished stamps today; the picker's explicit none sends null")
    func pickerRules() async throws {
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "book-1"))
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        try await store.applyFeed([ReadingStatsBookStateRow(bookId: "book-1", rev: 5, deleted: false, status: .reading,
                                                        startedAt: "2026-12-01")])
        let finished = await store.setStatus(.finished, fingerprintKey: key, today: "2026-12-13")
        #expect(finished == ReadingStatusInfo(status: .finished, startedAt: "2026-12-01", finishedAt: "2026-12-13"))
        let op = object(try #require(await store.claimPushOps().first).json)
        #expect(op["base_rev"] == .int(5))
        #expect(op["fields"] == .object(["status": .string("finished"), "finished_at": .string("2026-12-13")]))

        // Edited again while the first op is in flight: a new op with every pending field.
        let cleared = await store.setStatus(nil, fingerprintKey: key, today: "2026-12-13")
        #expect(cleared.status == nil)
        let next = object(try #require(await store.claimPushOps().first).json)
        #expect(next["op_id"] != op["op_id"])
        #expect(next["fields"] == .object(["status": .null, "finished_at": .string("2026-12-13")]))
    }

    @Test("Applied status ops settle into the server state; conflicts adopt the server entity")
    func statusResults() async throws {
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "book-1"))
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        await store.setStatus(.dnf, fingerprintKey: key, today: "2026-12-13")
        let sent = try #require(await store.claimPushOps().first)
        await store.statusResult(fingerprintKey: key, opId: sent.opId, outcome: .applied(bookId: "book-1", rev: 12, row: nil))
        #expect(await store.statusInfo(fingerprintKey: key).status == .dnf)
        #expect(await store.claimPushOps().isEmpty)

        await store.setStatus(.reading, fingerprintKey: key, today: "2026-12-14")
        let second = try #require(await store.claimPushOps().first)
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
        let op = try #require(await store.claimPushOps().first)
        #expect(object(op.json)["book"] == .object(["sha256": .string(sha)]))
        await store.statusResult(fingerprintKey: key, opId: op.opId, outcome: .retry)
        #expect(await store.statusInfo(fingerprintKey: key).status == .want)
        #expect(await store.claimPushOps().count == 1)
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
        try await store.applyFeed(rows)
        #expect(await store.statusInfo(fingerprintKey: key).status == .finished)
        // An older row never overwrites a newer one.
        try await store.applyFeed([ReadingStatsBookStateRow(bookId: "book-1", rev: 900, deleted: false, status: .want)])
        #expect(await store.statusInfo(fingerprintKey: key).status == .finished)
        try await store.applyFeed([ReadingStatsBookStateRow(bookId: "book-1", rev: 1100, deleted: true)])
        #expect(await store.statusInfo(fingerprintKey: key).status == nil)
    }

    @Test("Local dates are Gregorian YYYY-MM-DD in the user's time zone")
    func dates() {
        let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
        // 2026-12-13T07:00Z is still the 12th in Los Angeles.
        let date = ISO8601DateFormatter().date(from: "2026-12-13T07:00:00Z")!
        #expect(ReadingStatusDate.string(from: date, timeZone: losAngeles) == "2026-12-12")
        #expect(ReadingStatusDate.string(from: date, timeZone: TimeZone(identifier: "UTC")!) == "2026-12-13")
        #expect(ReadingStatusDate.isValid("2026-02-28"))
        #expect(!ReadingStatusDate.isValid("2026-02-30"))
        #expect(!ReadingStatusDate.isValid("1899-12-31"))
    }

    @Test("Dates stay Gregorian under a Buddhist or Islamic device calendar (review #13)")
    func gregorianUnderOtherCalendars() {
        let date = ISO8601DateFormatter().date(from: "2026-12-13T12:00:00Z")!
        let utc = TimeZone(identifier: "UTC")!
        // The device calendar is not consulted at all; a Buddhist calendar would say 2569.
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = utc
        #expect(buddhist.component(.year, from: date) == 2569)
        #expect(ReadingStatusDate.string(from: date, timeZone: utc) == "2026-12-13")
    }

    // MARK: - Review round 1

    @Test("Each account has its own sessions, statuses and checkpoint (review #1)")
    func accountPartitions() async throws {
        let directory = readingStatsTempDirectory()
        let resolver = FakeReadingStatsResolver()
        let store = ReadingStatsStore(directory: directory, resolver: resolver, account: "server\nuser-a")
        let a = session()
        await store.sessionEnded(open(id: a.id, lastActivity: 600), closed: a)
        await store.setStatus(.dnf, fingerprintKey: key, today: "2026-12-13")
        await store.saveCheckpoint(open(lastActivity: 90))

        // User B signs in on the same server (same tenant): nothing of A's.
        await store.setAccount("server\nuser-b")
        #expect(await store.queuedSessions.isEmpty)
        #expect(await store.claimPushOps().isEmpty)
        #expect(await store.statusInfo(fingerprintKey: key).status == nil)
        #expect(await store.checkpoint == nil)

        // Signed out: nothing is kept.
        await store.setAccount(nil)
        let loose = session()
        await store.sessionEnded(open(id: loose.id, lastActivity: 600), closed: loose)
        await store.setAccount("server\nuser-b")
        #expect(await store.queuedSessions.isEmpty)

        // A again: all of A's state is back.
        await store.setAccount("server\nuser-a")
        #expect(await store.queuedSessions.map(\.session.id) == [a.id])
        #expect(await store.statusInfo(fingerprintKey: key).status == .dnf)
        #expect(await store.checkpoint != nil)
    }

    @Test("A's force-quit checkpoint is recovered into A when A is the account again (review #1)")
    func recoveryPerAccount() async throws {
        let directory = readingStatsTempDirectory()
        let store = ReadingStatsStore(directory: directory, resolver: FakeReadingStatsResolver(), account: "a")
        let checkpoint = open(lastActivity: 300)
        await store.saveCheckpoint(checkpoint)
        await store.setAccount("b")
        let machine = ReadingSessionMachine()
        await store.installRecovery { machine.recover($0) }
        #expect(await store.queuedSessions.isEmpty)
        await store.setAccount("a")
        #expect(await store.queuedSessions.map(\.session.id) == [checkpoint.id])
        #expect(await store.checkpoint == nil)
    }

    @Test("After an epoch change a linked book's session goes by sha256 with a fresh op id (review #2)")
    func epochSendsBySha() async throws {
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "book-1"))
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        let a = session()
        await store.sessionEnded(open(id: a.id, lastActivity: 600), closed: a)
        let before = try #require(await store.claimPushOps().first)
        #expect(object(before.json)["book_id"] == .string("book-1"))

        // Restored server: the link survives locally, but book-1 may not exist.
        try await store.applySnapshot([], recovery: .epochChanged)
        await resolver.setContext(tenant: "tenantA", epoch: "ep2")
        let after = try #require(await store.claimPushOps().first)
        #expect(after.opId != before.opId)
        #expect(object(after.json)["book"] == .object(["sha256": .string(sha)]))
        #expect(object(after.json)["book_id"] == nil)
        #expect(object(after.json)["id"] == object(before.json)["id"])
        #expect(object(after.json)["fields"] == object(before.json)["fields"])
        // Re-made once: the next claim replays it.
        #expect(try #require(await store.claimPushOps().first).opId == after.opId)
    }

    @Test("A pruned resync replays queued ops unchanged, even when it links the book (review #2)")
    func prunedReplaysUnchanged() async throws {
        let resolver = FakeReadingStatsResolver()
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        let a = session()
        await store.sessionEnded(open(id: a.id, lastActivity: 600), closed: a)
        await store.setStatus(.want, fingerprintKey: key, today: "2026-12-13")
        let before = await store.claimPushOps()
        #expect(before.count == 2)
        await resolver.set(key, .linked(bookId: "book-1"))
        try await store.applySnapshot([], recovery: .pruned)
        let after = await store.claimPushOps()
        #expect(after.map(\.opId) == before.map(\.opId))
        for (x, y) in zip(before, after) { #expect(x.json == y.json) }
    }

    @Test("After an epoch change sessions and edits on purged books are dropped")
    func epochDropsPurged() async throws {
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "book-1"))
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        let a = session()
        await store.sessionEnded(open(id: a.id, lastActivity: 600), closed: a)
        await store.setStatus(.want, fingerprintKey: key, today: "2026-12-13")
        await resolver.setContext(tenant: "tenantA", epoch: "ep2")
        await resolver.set(key, .purged)
        #expect(await store.claimPushOps().isEmpty)
        #expect(await store.queuedSessions.isEmpty)
        #expect(await store.pendingEdits.isEmpty)
    }

    @Test("A tenant change keeps a never-synced book's sessions and edits, drops evicted ones (review #3, #4)")
    func tenantChangeEviction() async throws {
        let resolver = FakeReadingStatsResolver()
        let localKey = "epub:\(String(repeating: "d", count: 64)):100"     // imported offline, never synced
        let evictedKey = key                                                 // the old tenant's book
        let keptKey = "epub:\(String(repeating: "f", count: 64)):200"       // also in the new tenant
        await resolver.set(evictedKey, .linked(bookId: "old-1"))
        await resolver.set(keptKey, .linked(bookId: "old-2"))
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        for bookKey in [localKey, evictedKey, keptKey] {
            let closed = ClosedReadingSession(id: UUID(), fingerprintKey: bookKey, startedAt: t0, durationSeconds: 600,
                                              startProgression: 0.1, endProgression: 0.2, pages: nil)
            await store.sessionEnded(open(id: closed.id, lastActivity: 600), closed: closed)
            await store.setStatus(.finished, fingerprintKey: bookKey, today: "2026-12-13")
        }
        // The new tenant's snapshot is applied: the evicted link is gone, the
        // kept book is linked to the new tenant's copy (same file).
        try await store.applySnapshot([], recovery: .tenantChanged)
        await resolver.setContext(tenant: "tenantB", epoch: "epB")
        await resolver.set(evictedKey, .unlinked)
        await resolver.set(keptKey, .linked(bookId: "new-2"))

        let ops = await store.claimPushOps()
        #expect(Set(await store.queuedSessions.map(\.session.fingerprintKey)) == [localKey, keptKey])
        #expect(Set(await store.pendingEdits.keys) == [localKey, keptKey])
        // Re-sent by sha256 (never the old tenant's book_id), status edits at base_rev 0.
        #expect(ops.count == 4)
        for op in ops {
            #expect(object(op.json)["book_id"] == nil)
            if case .status = op.target { #expect(object(op.json)["base_rev"] == .int(0)) }
        }
    }

    @Test("Epoch recovery re-sends acknowledged statuses the restored server lost, with all fields (review #5)")
    func epochRebuildsLostRows() async throws {
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "book-1"))
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        try await store.applyFeed([ReadingStatsBookStateRow(bookId: "book-1", rev: 40, deleted: false, status: .finished,
                                                            startedAt: "2026-11-01", finishedAt: "2026-11-20")])
        #expect(await store.claimPushOps().isEmpty)

        // The backup predates that row.
        try await store.applySnapshot([], recovery: .epochChanged)
        await resolver.setContext(tenant: "tenantA", epoch: "ep2")
        #expect(await store.statusInfo(fingerprintKey: key)
                == ReadingStatusInfo(status: .finished, startedAt: "2026-11-01", finishedAt: "2026-11-20"))
        let op = object(try #require(await store.claimPushOps().first).json)
        #expect(op["book"] == .object(["sha256": .string(sha)]))
        #expect(op["base_rev"] == .int(0))
        #expect(op["fields"] == .object(["status": .string("finished"), "started_at": .string("2026-11-01"),
                                         "finished_at": .string("2026-11-20")]))
    }

    @Test("Epoch recovery does not re-send a row the snapshot still has")
    func epochKeepsSeenRows() async throws {
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "book-1"))
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        let row = ReadingStatsBookStateRow(bookId: "book-1", rev: 40, deleted: false, status: .reading, startedAt: "2026-11-01")
        try await store.applyFeed([row])
        try await store.applySnapshot([row], recovery: .epochChanged)
        #expect(await store.claimPushOps().isEmpty)
        #expect(await store.statusInfo(fingerprintKey: key).status == .reading)
    }

    @Test("base_rev is the row the user edited: a later pull or a retry does not move it (review #6)")
    func baseRevFrozenAtEdit() async throws {
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "book-1"))
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        try await store.applyFeed([ReadingStatsBookStateRow(bookId: "book-1", rev: 10, deleted: false, status: .reading)])
        // Offline: the user marks it finished...
        await store.setStatus(.finished, fingerprintKey: key, today: "2026-12-13")
        // ...then another device's `dnf` (rev 11) is pulled before the push.
        try await store.applyFeed([ReadingStatsBookStateRow(bookId: "book-1", rev: 11, deleted: false, status: .dnf)])
        let first = try #require(await store.claimPushOps().first)
        #expect(object(first.json)["base_rev"] == .int(10))   // the server reports a conflict, not an overwrite
        await store.statusResult(fingerprintKey: key, opId: first.opId, outcome: .retry)
        let retried = try #require(await store.claimPushOps().first)
        #expect(retried.opId == first.opId)
        #expect(retried.json == first.json)
    }

    @Test("A feed that cannot be saved throws, so the sync cursor does not move past it (review #7)")
    func feedSaveFailureThrows() async throws {
        // A plain file where the directory should be: every write fails.
        let blocker = readingStatsTempDirectory()
        try Data("x".utf8).write(to: blocker)
        let store = ReadingStatsStore(directory: blocker, resolver: FakeReadingStatsResolver(), account: "a")
        await #expect(throws: (any Error).self) {
            try await store.applyFeed([ReadingStatsBookStateRow(bookId: "b", rev: 1, deleted: false, status: .want)])
        }
        await #expect(throws: (any Error).self) {
            try await store.applySnapshot([], recovery: .epochChanged)
        }
        let a = session()
        #expect(await store.sessionEnded(open(id: a.id, lastActivity: 600), closed: a) == false)
        #expect(await store.queuedSessions.count == 1)   // kept in memory, saved with the next change
    }

    @Test("An unreadable file is moved aside, never overwritten (review #7)")
    func unreadableFileKept() async throws {
        let directory = readingStatsTempDirectory()
        let first = ReadingStatsStore(directory: directory, resolver: FakeReadingStatsResolver(), account: "a")
        await first.saveCheckpoint(open(lastActivity: 10))
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let file = try #require(files.first { $0.pathExtension == "json" })
        try Data("{ not json".utf8).write(to: file)

        let relaunched = ReadingStatsStore(directory: directory, resolver: FakeReadingStatsResolver(), account: "a")
        #expect(await relaunched.checkpoint == nil)
        let after = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let aside = try #require(after.first { $0.lastPathComponent.contains("unreadable") })
        #expect(try Data(contentsOf: aside) == Data("{ not json".utf8))
    }

    @Test("The queue has no cap: every session waits for the server (review #8)")
    func noQueueCap() async throws {
        let store = ReadingStatsStore(directory: nil, resolver: FakeReadingStatsResolver())
        for _ in 0..<5_001 {
            let closed = session()
            await store.sessionEnded(open(id: closed.id, lastActivity: 600), closed: closed)
        }
        #expect(await store.queuedSessions.count == 5_001)
    }

    @Test("Ops already sent this cycle are skipped, so retries never starve the rest (review #9)")
    func claimSkipsAttempted() async throws {
        let store = ReadingStatsStore(directory: nil, resolver: FakeReadingStatsResolver())
        for _ in 0..<(ReadingStatsStore.maxOpsPerPush + 5) {
            let closed = session()
            await store.sessionEnded(open(id: closed.id, lastActivity: 600), closed: closed)
        }
        await store.setStatus(.want, fingerprintKey: key, today: "2026-12-13")
        let first = await store.claimPushOps()
        #expect(first.count == ReadingStatsStore.maxOpsPerPush)
        #expect(first.first?.target == .status(fingerprintKey: key))   // status edits are never behind sessions
        let second = await store.claimPushOps(excluding: Set(first.map(\.target)))
        #expect(second.count == 6)
        #expect(Set(second.map(\.target)).isDisjoint(with: Set(first.map(\.target))))
    }

    @Test("Reopening a book after a finished read clears the old finish date (review #14)")
    func reReadClearsFinishDate() async throws {
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "book-1"))
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        try await store.applyFeed([ReadingStatsBookStateRow(bookId: "book-1", rev: 7, deleted: false, status: .want,
                                                            startedAt: "2026-01-01", finishedAt: "2026-02-01")])
        let info = await store.bookOpened(fingerprintKey: key, today: "2026-12-13")
        #expect(info == ReadingStatusInfo(status: .reading, startedAt: "2026-12-13", finishedAt: nil))
        let op = object(try #require(await store.claimPushOps().first).json)
        #expect(op["fields"] == .object(["status": .string("reading"), "started_at": .string("2026-12-13"),
                                         "finished_at": .null]))
    }
}
