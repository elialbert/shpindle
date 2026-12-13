// Purpose: Task 0180 review rounds 2 and 3 — every write names its account, every
// queued item carries the tenant/epoch/book it was written under, and each
// claim judges items by that origin (§24.4, §9). Also: tombstones are never
// rebuilt, failed saves are retried and survive an account switch, and a
// status write racing an account switch never lands in the new account.

import Foundation
import Testing
@testable import Shpindle

/// A resolver that can hold its answer, to let the account switch mid-call.
private actor GatedResolver: ReadingStatsBookResolving {
    private var gated = false
    private var waiting: CheckedContinuation<Void, Never>?
    private var arrived: CheckedContinuation<Void, Never>?

    func close() { gated = true }

    func waitUntilWaiting() async {
        guard waiting == nil else { return }
        await withCheckedContinuation { arrived = $0 }
    }

    func open() {
        gated = false
        waiting?.resume()
        waiting = nil
    }

    func readingStatsContext(fingerprintKeys: Set<String>) async -> ReadingStatsContext {
        if gated {
            await withCheckedContinuation { continuation in
                waiting = continuation
                arrived?.resume()
                arrived = nil
            }
        }
        var context = ReadingStatsContext(account: nil, tenant: "tenantA", epoch: "ep1")
        for key in fingerprintKeys { context.links[key] = .unlinked }
        return context
    }

    func readingStatsFingerprintKey(bookId: String) async -> String? { nil }
}

@Suite("Reading stats origins and reconciliation (task 0180 review 2)")
struct ReadingStatsReconcileTests {
    private let sha = String(repeating: "c", count: 64)
    private var key: String { "epub:\(sha):4096" }
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func closed(_ bookKey: String? = nil) -> ClosedReadingSession {
        ClosedReadingSession(id: UUID(), fingerprintKey: bookKey ?? key, startedAt: t0, durationSeconds: 600,
                             startProgression: 0.1, endProgression: 0.3, pages: nil)
    }

    private func open(_ session: ClosedReadingSession) -> OpenReadingSession {
        OpenReadingSession(id: session.id, book: ReadingSessionBook(fingerprintKey: session.fingerprintKey, hasRealPages: false),
                           startedAt: session.startedAt, lastActivity: session.startedAt.addingTimeInterval(600))
    }

    private func object(_ json: ShpindexJSONValue) -> [String: ShpindexJSONValue] {
        if case .object(let dict) = json { return dict }
        return [:]
    }

    // MARK: #1 account of each write

    @Test("A session written for another account goes to that account's file, never the active one")
    func sessionGoesToItsAccount() async throws {
        let directory = readingStatsTempDirectory()
        let store = ReadingStatsStore(directory: directory, resolver: FakeReadingStatsResolver(), account: "b")
        let a = closed()
        await store.sessionEnded(open(a), closed: a, owner: .account("a"))
        #expect(await store.queuedSessions.isEmpty)
        // Made signed out: kept nowhere.
        let loose = closed()
        await store.sessionEnded(open(loose), closed: loose, owner: .account(nil))
        #expect(await store.queuedSessions.isEmpty)
        await store.setAccount("a")
        #expect(await store.queuedSessions.map(\.session.id) == [a.id])
    }

    @Test("A status write whose account switches while it waits is dropped, not written into the new account")
    func statusRacingSwitch() async throws {
        let gate = GatedResolver()
        let store = ReadingStatsStore(directory: readingStatsTempDirectory(), resolver: gate, account: "a")
        await gate.close()
        let key = key
        let write = Task { await store.setStatus(.dnf, fingerprintKey: key, today: "2026-12-13", owner: .account("a")) }
        await gate.waitUntilWaiting()
        await store.setAccount("b")
        await gate.open()
        _ = await write.value
        #expect(await store.pendingEdits.isEmpty)
        #expect(await store.statusInfo(fingerprintKey: key).status == nil)
    }

    @Test("A session belongs to the account it started in, even if it ends after a sign-out")
    @MainActor
    func recorderSessionOwner() async throws {
        let directory = readingStatsTempDirectory()
        let store = ReadingStatsStore(directory: directory, resolver: FakeReadingStatsResolver(), account: "a")
        let clock = ReadingTestClock(t0)
        let recorder = ReadingSessionRecorder(store: store, now: { clock.now }, sleep: ManualSleeper().sleep,
                                              checkpointInterval: 30, observeApp: false)
        final class Box { var owner: ReadingStatsOwner = .account("a") }
        let box = Box()
        recorder.owner = { box.owner }
        let reader = UUID()
        recorder.readerOpened(fingerprintKey: key, hasRealPages: false, token: reader)
        recorder.readerPosition(totalProgression: 0.2, page: nil, token: reader)
        clock.advance(120)
        recorder.readerActivity(token: reader)
        await recorder.flushWrites()
        // B signs in (the coordinator switches the store); the session then ends.
        box.owner = .account("b")
        await store.setAccount("b")
        recorder.readerClosed(token: reader)
        await recorder.flushWrites()
        #expect(await store.queuedSessions.isEmpty)
        await store.setAccount("a")
        #expect(await store.queuedSessions.count == 1)
        #expect(await store.queuedSessions.first?.session.durationSeconds == 120)
    }

    // MARK: #4, #18 origins

    @Test("The decision table: same context keeps, other epoch re-sends, other tenant drops evicted books")
    func decisions() {
        let now = ReadingStatsContext(tenant: "T2", epoch: "e2")
        typealias O = ReadingStatsStore.Origin
        #expect(ReadingStatsStore.decide(O(tenant: "T2", epoch: "e2", bookId: "b"), link: .linked(bookId: "b"), current: now) == .keep)
        #expect(ReadingStatsStore.decide(O(tenant: "T2", epoch: "e1", bookId: "b"), link: .linked(bookId: "b"), current: now) == .resend)
        #expect(ReadingStatsStore.decide(O(tenant: "T1", epoch: "e1", bookId: "old"), link: .unlinked, current: now) == .drop)
        #expect(ReadingStatsStore.decide(O(tenant: "T1", epoch: "e1", bookId: "old"), link: .linked(bookId: "new"), current: now) == .resend)
        #expect(ReadingStatsStore.decide(O(tenant: "T1", epoch: "e1", bookId: nil), link: .unlinked, current: now) == .resend)
        #expect(ReadingStatsStore.decide(O(tenant: nil, epoch: nil, bookId: nil), link: .unlinked, current: now) == .keep)
        #expect(ReadingStatsStore.decide(nil, link: .linked(bookId: "b"), current: now) == .keep)
        #expect(ReadingStatsStore.decide(O(tenant: "T2", epoch: "e2", bookId: "b"), link: .purged, current: now) == .drop)
    }

    @Test("A session that started on an old-tenant book and ends after the tenant change is dropped (review #18)")
    func sessionEndingAfterTenantChange() async throws {
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "old-1"))
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        let session = closed()
        await store.saveCheckpoint(open(session))        // started under tenantA, book old-1
        // The tenant change completes (stats, then the sync store) while it is open.
        try await store.applySnapshot([], recovery: .tenantChanged)
        await resolver.setContext(tenant: "tenantB", epoch: "epB")
        await resolver.set(key, .unlinked)                // evicted
        await store.sessionEnded(open(session), closed: session)
        #expect(await store.queuedSessions.count == 1)
        #expect(await store.claimPushOps().isEmpty)
        #expect(await store.queuedSessions.isEmpty)
    }

    @Test("An item whose link the claim did not read is neither judged nor sent (review #4)")
    func unreadLinkWaits() async throws {
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "old-1"))
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        await store.setStatus(.want, fingerprintKey: key, today: "2026-12-13")
        await resolver.setContext(tenant: "tenantB", epoch: "epB")
        await resolver.set(key, .linked(bookId: "new-1"))   // the new tenant has the book
        await resolver.setUnread([key])
        #expect(await store.claimPushOps().isEmpty)
        #expect(await store.pendingEdits[key] != nil)        // not taken for an evicted book
        await resolver.setUnread([])
        let op = try #require(await store.claimPushOps().first)
        #expect(object(op.json)["book"] == .object(["sha256": .string(sha)]))
        #expect(object(op.json)["base_rev"] == .int(0))
    }

    // MARK: #19 an account back after a while

    @Test("An account's queue kept while it was away is judged by where it was written (review #19)")
    func archivedQueueReconciled() async throws {
        let directory = readingStatsTempDirectory()
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "book-1"))
        await resolver.setContext(account: "a", tenant: "tenantA", epoch: "ep1")
        let store = ReadingStatsStore(directory: directory, resolver: resolver, account: "a")
        let session = closed()
        await store.sessionEnded(open(session), closed: session)
        let sent = try #require(await store.claimPushOps().first)   // frozen on book-1, then lost
        #expect(object(sent.json)["book_id"] == .string("book-1"))

        // B uses the device; the sync store belongs to B.
        await store.setAccount("b")
        await resolver.setContext(account: "b", tenant: "tenantB", epoch: "epB")
        #expect(await store.claimPushOps().isEmpty)

        // A is back; before A's first pull the sync store has no tenant: nothing goes.
        await store.setAccount("a")
        await resolver.setContext(account: "a", tenant: nil, epoch: nil)
        #expect(await store.claimPushOps().isEmpty)
        // A's server was restored while A was away: the op is re-made by sha256.
        await resolver.setContext(account: "a", tenant: "tenantA", epoch: "ep2")
        let again = try #require(await store.claimPushOps().first)
        #expect(again.opId != sent.opId)
        #expect(object(again.json)["book"] == .object(["sha256": .string(sha)]))
        #expect(object(again.json)["id"] == object(sent.json)["id"])
    }

    @Test("Nothing is claimed while the sync store holds another account")
    func otherAccountsSyncState() async {
        let resolver = FakeReadingStatsResolver()
        await resolver.setContext(account: "b", tenant: "tenantB", epoch: "epB")
        let store = ReadingStatsStore(directory: nil, resolver: resolver, account: "a")
        let session = closed()
        await store.sessionEnded(open(session), closed: session)
        #expect(await store.claimPushOps().isEmpty)
        #expect(await store.queuedSessions.count == 1)
    }

    @Test("Pulled rows from another tenant or epoch replace the ones held")
    func feedFromAnotherContext() async throws {
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "book-1"))
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        let old = ReadingStatsServerContext(tenant: "tenantA", epoch: "ep1")
        try await store.applyFeed([ReadingStatsBookStateRow(bookId: "book-1", rev: 90, deleted: false, status: .finished)],
                                  context: old)
        // Back in a restored epoch, the row comes again at a lower rev.
        try await store.applyFeed([ReadingStatsBookStateRow(bookId: "book-1", rev: 3, deleted: false, status: .reading)],
                                  context: ReadingStatsServerContext(tenant: "tenantA", epoch: "ep2"))
        #expect(await store.statusInfo(fingerprintKey: key).status == .reading)
    }

    // MARK: #20 tombstones

    @Test("Epoch recovery never re-sends a status the snapshot holds a tombstone for (review #20)")
    func tombstoneNotRebuilt() async throws {
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "book-1"))
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        try await store.applyFeed([ReadingStatsBookStateRow(bookId: "book-1", rev: 40, deleted: false, status: .finished)])
        try await store.applySnapshot(
            [ReadingStatsBookStateRow(bookId: "book-1", rev: 41, deleted: true)], recovery: .epochChanged
        )
        #expect(await store.pendingEdits.isEmpty)
        #expect(await store.statusInfo(fingerprintKey: key).status == nil)
        #expect(await store.claimPushOps().isEmpty)
    }

    // MARK: #7 durability

    @Test("A failed save is retried on a timer until it lands (review #7)")
    func failedSaveRetried() async throws {
        let directory = readingStatsTempDirectory()
        try Data("x".utf8).write(to: directory)   // a file where the folder should be
        let store = ReadingStatsStore(directory: directory, resolver: FakeReadingStatsResolver(), account: "a",
                                      retryDelay: .milliseconds(20))
        let session = closed()
        #expect(await store.sessionEnded(open(session), closed: session) == false)
        #expect(await store.hasUnsavedChanges)
        try FileManager.default.removeItem(at: directory)
        await pollUntil { await !store.hasUnsavedChanges }
        let relaunched = ReadingStatsStore(directory: directory, resolver: FakeReadingStatsResolver(), account: "a")
        #expect(await relaunched.queuedSessions.map(\.session.id) == [session.id])
    }

    @Test("An account switch keeps a partition that could not be saved, and saves it later (review #7)")
    func unsavedPartitionSurvivesSwitch() async throws {
        let directory = readingStatsTempDirectory()
        try Data("x".utf8).write(to: directory)
        let store = ReadingStatsStore(directory: directory, resolver: FakeReadingStatsResolver(), account: "a",
                                      retryDelay: .seconds(60))
        let session = closed()
        await store.sessionEnded(open(session), closed: session)
        await store.setAccount("b")
        #expect(await store.queuedSessions.isEmpty)
        await store.setAccount("a")
        #expect(await store.queuedSessions.map(\.session.id) == [session.id])
    }

    // MARK: - Review round 3

    private func book(_ id: String, sha: String, purged: Bool = false) -> ShpindexBookRecord {
        ShpindexBookRecord(bookId: id, fingerprintKey: nil, fileSha256: sha, rev: 1, removed: false, purged: purged)
    }

    @Test("An old-tenant book the tenant snapshot did not have stays evicted, even if a copy is linked later (round 3 a)")
    func evictionDecisionPersists() async throws {
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "old-1"))
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        let session = closed()
        await store.sessionEnded(open(session), closed: session)
        await store.setStatus(.finished, fingerprintKey: key, today: "2026-12-13")
        // The new tenant's snapshot has no copy of the file.
        try await store.applySnapshot([], books: [], recovery: .tenantChanged,
                                      context: ReadingStatsServerContext(tenant: "tenantB", epoch: "epB"))
        await resolver.setContext(tenant: "tenantB", epoch: "epB")
        // Before the next claim, another device adds the same file to tenantB.
        await resolver.set(key, .linked(bookId: "new-9"))
        #expect(await store.claimPushOps().isEmpty)
        #expect(await store.queuedSessions.isEmpty)
        #expect(await store.pendingEdits.isEmpty)
    }

    @Test("An old-tenant book the tenant snapshot had is re-sent by sha256 (round 3 a)")
    func evictionDecisionKeepsLiveFiles() async throws {
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "old-1"))
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        let session = closed()
        await store.sessionEnded(open(session), closed: session)
        try await store.applySnapshot([], books: [book("new-1", sha: sha)], recovery: .tenantChanged,
                                      context: ReadingStatsServerContext(tenant: "tenantB", epoch: "epB"))
        await resolver.setContext(tenant: "tenantB", epoch: "epB")
        await resolver.set(key, .linked(bookId: "new-1"))
        let op = try #require(await store.claimPushOps().first)
        #expect(object(op.json)["book"] == .object(["sha256": .string(sha)]))
    }

    @Test("Epoch recovery re-makes queued ops even when the epoch string did not change (round 3 b)")
    func epochRecoveryWithSameString() async throws {
        let resolver = FakeReadingStatsResolver()
        await resolver.set(key, .linked(bookId: "book-1"))
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        try await store.applyFeed([ReadingStatsBookStateRow(bookId: "book-1", rev: 12, deleted: false, status: .reading)])
        let session = closed()
        await store.sessionEnded(open(session), closed: session)
        await store.setStatus(.dnf, fingerprintKey: key, today: "2026-12-13")
        let before = await store.claimPushOps()        // frozen: book_id book-1, base_rev 12
        #expect(before.count == 2)
        let other = closed("epub:\(String(repeating: "9", count: 64)):1")
        await store.sessionEnded(open(other), closed: other)

        // §9: restore detected by rev > head_rev; the epoch string is the same.
        try await store.applySnapshot(
            [], books: [book("gone-1", sha: String(repeating: "9", count: 64), purged: true)],
            recovery: .epochChanged, context: ReadingStatsServerContext(tenant: "tenantA", epoch: "ep1")
        )
        let after = await store.claimPushOps()
        #expect(after.count == 2)                       // the purged book's session is dropped
        #expect(Set(after.map(\.opId)).isDisjoint(with: Set(before.map(\.opId))))
        for op in after {
            #expect(object(op.json)["book"] == .object(["sha256": .string(sha)]))
            if case .status = op.target { #expect(object(op.json)["base_rev"] == .int(0)) }
        }
    }

    @Test("An account back after a restore re-sends statuses the server lost, once its pull completes (round 3 c)")
    func returningAccountRebuild() async throws {
        let resolver = FakeReadingStatsResolver()
        let lostKey = key
        let keptKey = "epub:\(String(repeating: "7", count: 64)):7"
        let deletedKey = "epub:\(String(repeating: "6", count: 64)):6"
        await resolver.set(lostKey, .linked(bookId: "book-1"))
        await resolver.set(keptKey, .linked(bookId: "book-2"))
        await resolver.set(deletedKey, .linked(bookId: "book-3"))
        let store = ReadingStatsStore(directory: nil, resolver: resolver)
        let ep1 = ReadingStatsServerContext(tenant: "tenantA", epoch: "ep1")
        try await store.applyFeed([
            ReadingStatsBookStateRow(bookId: "book-1", rev: 40, deleted: false, status: .finished,
                                     startedAt: "2026-11-01", finishedAt: "2026-11-20"),
            ReadingStatsBookStateRow(bookId: "book-2", rev: 41, deleted: false, status: .reading),
            ReadingStatsBookStateRow(bookId: "book-3", rev: 42, deleted: false, status: .want),
        ], context: ep1)

        // The account comes back; the cursorless pull runs in the restored epoch.
        let ep2 = ReadingStatsServerContext(tenant: "tenantA", epoch: "ep2")
        try await store.applyFeed([ReadingStatsBookStateRow(bookId: "book-2", rev: 5, deleted: false, status: .dnf)],
                                  context: ep2)
        try await store.applyFeed([ReadingStatsBookStateRow(bookId: "book-3", rev: 6, deleted: true)], context: ep2)
        try await store.feedCompleted()

        #expect(await store.statusInfo(fingerprintKey: lostKey)
                == ReadingStatusInfo(status: .finished, startedAt: "2026-11-01", finishedAt: "2026-11-20"))
        #expect(await store.statusInfo(fingerprintKey: keptKey).status == .dnf)
        #expect(await store.statusInfo(fingerprintKey: deletedKey).status == nil)
        #expect(Set(await store.pendingEdits.keys) == [lostKey])
        let op = object(try #require(await store.claimPushOps().first).json)
        #expect(op["book"] == .object(["sha256": .string(sha)]))
        #expect(op["base_rev"] == .int(0))
        // Done once.
        try await store.feedCompleted()
        #expect(await store.pendingEdits.count == 1)
    }
}

