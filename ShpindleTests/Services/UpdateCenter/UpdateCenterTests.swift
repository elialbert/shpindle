// Purpose: The in-app update center (task 0219): entries from pull fixtures served by a
// fake server, first-sync baseline, dedupe, prune/cap, category switches, sync problems.

import Foundation
import SwiftData
import Testing
@testable import Shpindle

private actor UpdateFeedTransport: ShpindexHTTPTransport {
    private var pages: [String]
    init(pages: [String]) { self.pages = pages }

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        guard request.url.path == "/v1/sync/changes" else {
            throw ShpindexSyncError.httpError(statusCode: 404, message: "unrouted")
        }
        let body = pages.isEmpty ? UpdateCenterTests.emptyPage : pages.removeFirst()
        return ShpindexHTTPResponse(statusCode: 200, body: Data(body.utf8))
    }
}

@Suite("Update center (task 0219)", .serialized)
struct UpdateCenterTests {
    static let emptyPage = """
    {"changes":[],"cursor":"i:ep1:tenantA:5","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":5}
    """
    private let baseURL = URL(string: "https://sync.example.test")!
    private let serverBookId = "6f1c2a8e-0b7d-4f43-9a51-3c0de2b1a777"
    private let sha = String(repeating: "b", count: 64)

    private var fingerprint: DocumentFingerprint {
        DocumentFingerprint(contentSHA256: sha, fileByteCount: 2048, format: .epub)
    }

    private func bookPage(title: String?, rev: Int64, cursorRev: Int64 = 7) -> String {
        let titleJSON = title.map { #","title":"\#($0)""# } ?? ""
        return """
        {"changes":[
          {"type":"book","id":"\(serverBookId)","rev":\(rev),"deleted":false,
           "data":{"removed":false\(titleJSON),"file":{"sha256":"\(sha)","fingerprint":"\(fingerprint.canonicalKey)"}}}
        ],"cursor":"i:ep1:tenantA:\(cursorRev)","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":\(cursorRev)}
        """
    }

    private func positionPage(rev: Int64) -> String {
        """
        {"changes":[
          {"type":"position","id":"\(serverBookId)","rev":\(rev),"deleted":false,
           "data":{"book_id":"\(serverBookId)",
                   "locator":{"href":"ch9.xhtml","type":"application/xhtml+xml","locations":{"progression":0.2,"totalProgression":0.61}},
                   "file_sha256":"\(sha)","device_id":"other","device_name":"Web",
                   "client_time":"2026-12-01T10:00:00Z","updated_at":"2026-12-01T10:00:01Z"}}
        ],"cursor":"i:ep1:tenantA:\(rev)","epoch":"ep1","tenant_id":"tenantA","has_more":false,"head_rev":\(rev)}
        """
    }

    private func makeClient(_ pages: [String], persistence: PersistenceActor) -> ShpindexInkSyncClient {
        ShpindexInkSyncClient(
            baseURL: baseURL, bearerToken: "tok", transport: UpdateFeedTransport(pages: pages), store: persistence
        )
    }

    /// A persistence with a cursor already stored, so the next pull is not a first sync.
    private func makeSyncedPersistence(linkedLocalBook: Bool = false) async throws -> PersistenceActor {
        let persistence = try PersistenceTestHelper.makePersistence()
        if linkedLocalBook {
            _ = try await PersistenceTestHelper.insertBook(persistence: persistence, title: "The Witch", sha: sha, byteCount: 2048)
        }
        #expect(try await persistence.prepareInkSyncAccount("acct", reset: false))
        if linkedLocalBook {
            let json = """
            {"id":"\(serverBookId)","rev":3,"title":"The Witch","authors":[],
             "file":{"sha256":"\(sha)","size":2048,"fingerprint":"\(fingerprint.canonicalKey)"}}
            """
            let book = try JSONDecoder().decode(ShpindexLibraryBook.self, from: Data(json.utf8))
            try await persistence.linkShpindexLibraryBook(book, fingerprint: fingerprint, accountKey: "acct")
        }
        _ = try await makeClient([Self.emptyPage], persistence: persistence).pullChanges()
        return persistence
    }

    private func withSwitches(_ values: [UpdateCategory: Bool], _ body: () async throws -> Void) async rethrows {
        let defaults = UserDefaults.standard
        let old = values.keys.map { ($0, defaults.object(forKey: $0.defaultsKey)) }
        for (category, value) in values { defaults.set(value, forKey: category.defaultsKey) }
        defer { for (category, value) in old { defaults.set(value, forKey: category.defaultsKey) } }
        try await body()
    }

    // MARK: - Pull fixtures

    @Test("A new shared book becomes one entry, titled from the feed")
    func newSharedBook() async throws {
        let persistence = try await makeSyncedPersistence()
        _ = try await makeClient([bookPage(title: "The Witch", rev: 8)], persistence: persistence).pullChanges()
        let entries = await persistence.fetchUpdateEntries()
        #expect(entries.count == 1)
        #expect(entries.first?.kind == .sharedBook)
        #expect(entries.first?.title == "The Witch")
        #expect(entries.first?.isRead == false)
        #expect(await persistence.unreadUpdateCount() == 1)
    }

    @Test("A feed without a title still makes an entry with generic text")
    func newSharedBookWithoutTitle() async throws {
        let persistence = try await makeSyncedPersistence()
        _ = try await makeClient([bookPage(title: nil, rev: 8)], persistence: persistence).pullChanges()
        #expect(await persistence.fetchUpdateEntries().map(\.title) == ["A new book"])
    }

    @Test("First sync on a new device baselines silently")
    func firstSyncRecordsNothing() async throws {
        let persistence = try PersistenceTestHelper.makePersistence()
        #expect(try await persistence.prepareInkSyncAccount("acct", reset: false))
        _ = try await makeClient([bookPage(title: "The Witch", rev: 3)], persistence: persistence).pullChanges()
        #expect(await persistence.fetchUpdateEntries().isEmpty)
        // The next pull is incremental, and the same book is no longer new.
        _ = try await makeClient([bookPage(title: "The Witch", rev: 4, cursorRev: 8)], persistence: persistence).pullChanges()
        #expect(await persistence.fetchUpdateEntries().isEmpty)
    }

    @Test("A book already on this device is not announced")
    func bookAlreadyLocal() async throws {
        let persistence = try PersistenceTestHelper.makePersistence()
        _ = try await PersistenceTestHelper.insertBook(persistence: persistence, sha: sha, byteCount: 2048)
        #expect(try await persistence.prepareInkSyncAccount("acct", reset: false))
        _ = try await makeClient([Self.emptyPage], persistence: persistence).pullChanges()
        _ = try await makeClient([bookPage(title: "The Witch", rev: 8)], persistence: persistence).pullChanges()
        #expect(await persistence.fetchUpdateEntries().isEmpty)
    }

    @Test("Repeated pulls of the same book stay one entry per kind")
    func dedupeAcrossPasses() async throws {
        let persistence = try await makeSyncedPersistence(linkedLocalBook: true)
        let client = makeClient([positionPage(rev: 8), positionPage(rev: 9), positionPage(rev: 10)], persistence: persistence)
        for _ in 0..<3 { _ = try await client.pullChanges() }
        let entries = await persistence.fetchUpdateEntries()
        #expect(entries.filter { $0.kind == .positionMoved }.count == 1)
        #expect(entries.first?.title == "The Witch")
        #expect(entries.first?.detail == "Position updated from Web")
    }

    @Test("A position this device pushed itself is not announced when it comes back")
    func ownPositionEchoIsDropped() async throws {
        let persistence = try PersistenceTestHelper.makePersistence()
        let drafts = await persistence.movedDrafts(
            positions: [(bookId: "b1", deviceName: "Sara's iPhone"), (bookId: "b2", deviceName: "Web"),
                        (bookId: "b3", deviceName: nil)],
            highlightBookIds: [], ownDeviceName: "Sara's iPhone"
        )
        #expect(drafts.map(\.bookServerId) == ["b2", "b3"])
        #expect(drafts.first?.detail == "Position updated from Web")
        // The real own name (what login registered) is the default.
        let echo = await persistence.movedDrafts(
            positions: [(bookId: "b1", deviceName: PersistenceActor.thisDeviceName)], highlightBookIds: []
        )
        #expect(echo.isEmpty)
    }

    @Test("Direct dedupe: same kind and book collapses while unread, a read one starts a new entry")
    func dedupeRules() async throws {
        let persistence = try PersistenceTestHelper.makePersistence()
        let draft = UpdateDraft(kind: .sharedBook, bookServerId: "b1", title: "A", detail: "d")
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        await persistence.recordUpdates([draft, draft], now: t0)
        await persistence.recordUpdates([draft], now: t0.addingTimeInterval(60))
        #expect(await persistence.fetchUpdateEntries(now: t0.addingTimeInterval(60)).count == 1)
        await persistence.markAllUpdatesRead(now: t0.addingTimeInterval(70))
        #expect(await persistence.unreadUpdateCount() == 0)
        await persistence.recordUpdates([draft], now: t0.addingTimeInterval(120))
        #expect(await persistence.fetchUpdateEntries(now: t0.addingTimeInterval(120)).count == 2)
        #expect(await persistence.unreadUpdateCount() == 1)
    }

    // MARK: - Prune and cap

    @Test("Entries older than 30 days are dropped")
    func pruneByAge() async throws {
        let persistence = try PersistenceTestHelper.makePersistence()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        await persistence.recordUpdates(
            [UpdateDraft(kind: .sharedBook, bookServerId: "old", title: "Old", detail: "d")],
            now: now.addingTimeInterval(-31 * 86_400)
        )
        await persistence.recordUpdates(
            [UpdateDraft(kind: .sharedBook, bookServerId: "new", title: "New", detail: "d")], now: now
        )
        #expect(await persistence.fetchUpdateEntries(now: now).map(\.title) == ["New"])
    }

    @Test("The list is capped at 200, newest kept")
    func capAt200() async throws {
        let persistence = try PersistenceTestHelper.makePersistence()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let drafts = (0..<230).map {
            UpdateDraft(kind: .sharedBook, bookServerId: "b\($0)", title: "Book \($0)", detail: "d")
        }
        for (index, draft) in drafts.enumerated() {
            await persistence.recordUpdates([draft], now: start.addingTimeInterval(Double(index)))
        }
        let entries = await persistence.fetchUpdateEntries(now: start.addingTimeInterval(300))
        #expect(entries.count == PersistenceActor.updateEntryCap)
        #expect(entries.first?.title == "Book 229")
        #expect(entries.last?.title == "Book 30")
    }

    // MARK: - Settings switches

    @Test("A category switched off records nothing; the others still do")
    func categorySwitch() async throws {
        try await withSwitches([.sharedBooks: false]) {
            let persistence = try await makeSyncedPersistence()
            _ = try await makeClient([bookPage(title: "The Witch", rev: 8)], persistence: persistence).pullChanges()
            #expect(await persistence.fetchUpdateEntries().isEmpty)
            await persistence.recordSyncProblem(pendingCount: 2)
            #expect(await persistence.fetchUpdateEntries().count == 1)
        }
        try await withSwitches([.syncProblems: false]) {
            let persistence = try PersistenceTestHelper.makePersistence()
            await persistence.recordSyncProblem(pendingCount: 2)
            #expect(await persistence.fetchUpdateEntries().isEmpty)
        }
    }

    // MARK: - Sync problems

    @Test("A sync problem is one row that keeps its first time, and clears on recovery")
    func syncProblemLifecycle() async throws {
        let persistence = try PersistenceTestHelper.makePersistence()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        await persistence.recordSyncProblem(pendingCount: 3, now: t0)
        await persistence.recordSyncProblem(pendingCount: 4, now: t0.addingTimeInterval(600))
        let entries = await persistence.fetchUpdateEntries(now: t0.addingTimeInterval(700))
        #expect(entries.count == 1)
        #expect(entries.first?.createdAt == t0)
        #expect(entries.first?.detail == "4 changes waiting, server unreachable")
        await persistence.clearSyncProblems()
        #expect(await persistence.fetchUpdateEntries().isEmpty)
    }

    @Test("Nothing waiting means no sync problem entry")
    func noPendingNoProblem() async throws {
        let persistence = try PersistenceTestHelper.makePersistence()
        await persistence.recordSyncProblem(pendingCount: 0)
        #expect(await persistence.fetchUpdateEntries().isEmpty)
    }

    @MainActor
    @Test("UpdateCenter turns failure into an entry via the pending-count seam, success clears it, sign-out wipes")
    func centerLifecycle() async throws {
        let persistence = try PersistenceTestHelper.makePersistence()
        let center = UpdateCenter(store: persistence, pendingChangeCount: { 3 })
        center.syncFailed()
        try await waitUntil { center.unreadCount == 1 }
        #expect(center.entries.first?.detail == "3 changes waiting, server unreachable")

        center.markAllRead()
        #expect(center.unreadCount == 0)
        center.syncSucceeded()
        try await waitUntil { center.entries.isEmpty }

        await persistence.recordUpdates([UpdateDraft(kind: .sharedBook, bookServerId: "b", title: "T", detail: "d")])
        try await waitUntil { center.entries.count == 1 }
        center.accountDidSignOut()
        #expect(center.entries.isEmpty)
        try await waitUntil { await persistence.fetchUpdateEntries().isEmpty }
    }

    @Test("A book deleted after its entry keeps the entry with its stored title")
    func deletedBookKeepsEntry() async throws {
        let persistence = try await makeSyncedPersistence(linkedLocalBook: true)
        _ = try await makeClient([positionPage(rev: 8)], persistence: persistence).pullChanges()
        let before = await persistence.fetchUpdateEntries()
        try await persistence.deleteBook(fingerprintKey: fingerprint.canonicalKey)
        let after = await persistence.fetchUpdateEntries()
        #expect(after.map(\.title) == before.map(\.title))
        #expect(after.first?.fingerprintKey == fingerprint.canonicalKey)
    }

    private func waitUntil(_ condition: @MainActor () async -> Bool) async throws {
        for _ in 0..<100 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("condition not met in time")
    }
}
