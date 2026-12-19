// Purpose: Task 0238. Teammates' new notes never reached the update center on Sara's phone.
// Root cause: the first team pull after updating from a build without task 0236 has a team
// cursor (the feed is not new) but no high-water mark, and 0236 made that pull silent. The
// pull carries every teammate note made since the phone last synced, so those were swallowed.
// These tests drive a team-feed page in the server's real shape (booksync `team.py`:
// UUID ids, microsecond times, position rows, payload-free tombstones) through
// `pullTeamChanges` into the update-center store.

import Foundation
import Testing
@testable import Shpindle

private actor RealTeamFeedTransport: ShpindexHTTPTransport {
    private var pages: [String]
    init(pages: [String]) { self.pages = pages }

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        switch request.url.path {
        case "/v1/team/changes":
            let body = pages.isEmpty ? UpdateCenterTeamNotesUpgradeTests.page([]) : pages.removeFirst()
            return ShpindexHTTPResponse(statusCode: 200, body: Data(body.utf8))
        case "/v1/team":
            return ShpindexHTTPResponse(statusCode: 200, body: Data(UpdateCenterTeamNotesUpgradeTests.members.utf8))
        default:
            throw ShpindexSyncError.httpError(statusCode: 404, message: "unrouted")
        }
    }
}

@Suite("Update center: teammates' notes after an app update (task 0238)", .serialized)
struct UpdateCenterTeamNotesUpgradeTests {
    static let eli = "d5719d8d-3f0a-4c55-9a7e-0e1f2a3b4c5d"
    static let sara = "f48c4080-6b1e-4d2a-8c3f-5a6b7c8d9e0f"
    static let bookId = "8469df4e-1a2b-4c3d-8e4f-5a6b7c8d9e01"
    static let members = """
    {"members":[{"id":"\(eli)","username":"eli","initial":"E","color_slot":3},
                {"id":"\(sara)","username":"sara","initial":"S","color_slot":1,"current":true}]}
    """
    private let sha = String(repeating: "e", count: 64)
    private var fingerprint: DocumentFingerprint {
        DocumentFingerprint(contentSHA256: sha, fileByteCount: 4096, format: .epub)
    }

    /// Sara's last sync on the old build (device clock), and Eli's rows after it (server clock).
    static let lastSyncBeforeUpdate = "2026-12-19T18:41:37.120000Z"

    static func page(_ items: [String], cursor: String = "ti:2", hasMore: Bool = false) -> String {
        #"{"changes":[\#(items.joined(separator: ","))],"cursor":"\#(cursor)","has_more":\#(hasMore),"head_rev":2490}"#
    }

    /// A live `team_annotation` row exactly as `team_annotation_data` builds it.
    static func annotation(
        id: String = UUID().uuidString.lowercased(), user: String = eli, kind: String = "highlight",
        note: String? = nil, created: String, updated: String? = nil, rev: Int = 2481
    ) -> String {
        let noteJSON = note.map { "\"\($0)\"" } ?? "null"
        return """
        {"type":"team_annotation","id":"\(id)","user_id":"\(user)","rev":\(rev),"deleted":false,
         "data":{"book_id":"\(bookId)","user_id":"\(user)","kind":"\(kind)",
                 "locator":{"href":"OEBPS/ch07.xhtml","type":"application/xhtml+xml",
                            "locations":{"progression":0.41,"totalProgression":0.12},
                            "text":{"highlight":"the stillness","before":"in ","after":" of"}},
                 "total_progression":0.12,"file_sha256":"\(String(repeating: "e", count: 64))",
                 "color":"yellow","style":null,"note":\(noteJSON),"title":null,"strokes":null,
                 "opacity":null,"width":null,"layout":null,
                 "client_created_at":"\(created)","created_at":"\(created)","updated_at":"\(updated ?? created)"}}
        """
    }

    /// A teammate's reading position (these dominate the real feed).
    static func position(rev: Int) -> String {
        """
        {"type":"team_position","id":"\(bookId)","user_id":"\(eli)","rev":\(rev),"deleted":false,
         "data":{"book_id":"\(bookId)","user_id":"\(eli)","locator":{"href":"OEBPS/ch07.xhtml","type":"application/xhtml+xml",
                 "locations":{"progression":0.5}},"total_progression":0.12,"device_id":"0a1b2c3d","client_time":"2026-12-19T20:11:02.5Z",
                 "file_sha256":"\(String(repeating: "e", count: 64))","updated_at":"2026-12-19T20:11:03.004512Z"}}
        """
    }

    /// A payload-free tombstone (deleted row: only book and user in `data`).
    static func tombstone(rev: Int) -> String {
        #"{"type":"team_annotation","id":"\#(UUID().uuidString.lowercased())","user_id":"\#(eli)","rev":\#(rev),"deleted":true,"data":{"book_id":"\#(bookId)","user_id":"\#(eli)"}}"#
    }

    /// Eli's 12-19 page: three highlights (one with a note), positions, and a deleted row.
    static var eliPage: String {
        page([
            annotation(created: "2026-12-19T19:48:10.512304Z", updated: "2026-12-19T19:48:12.004871Z", rev: 2482),
            position(rev: 2483),
            annotation(created: "2026-12-19T20:09:44.100000Z", rev: 2484),
            annotation(note: "this is the whole book", created: "2026-12-19T20:10:01.734002Z",
                       updated: "2026-12-19T20:10:20.381114Z", rev: 2485),
            position(rev: 2486),
            tombstone(rev: 2489),
        ])
    }

    // MARK: - Setup

    /// Sara's phone as it was on the build before 0236: the book downloaded and linked, the
    /// team feed synced before (a cursor), and no team high-water mark.
    private func makeUpdatedPhone(teamSynced: Bool = true) async throws -> PersistenceActor {
        TeamUpdateNoteStore.standard.clearAll()
        UserDefaults.standard.removeObject(forKey: UpdateCategory.teammates.defaultsKey)
        let persistence = try PersistenceTestHelper.makePersistence()
        _ = try await PersistenceTestHelper.insertBook(
            persistence: persistence, title: "The Broken Earth (Book 1-3)", sha: sha, byteCount: 4096)
        #expect(try await persistence.prepareInkSyncAccount("acct-0238", reset: false))
        let json = """
        {"id":"\(Self.bookId)","rev":3,"title":"The Broken Earth (Book 1-3)","authors":[],
         "file":{"sha256":"\(sha)","size":4096,"fingerprint":"\(fingerprint.canonicalKey)"}}
        """
        let book = try JSONDecoder().decode(ShpindexLibraryBook.self, from: Data(json.utf8))
        try await persistence.linkShpindexLibraryBook(book, fingerprint: fingerprint, accountKey: "acct-0238")
        // The old build pulled the team feed (ink only): a cursor, nothing else.
        if teamSynced {
            try await persistence.applyIncrementalTeamPull(TeamInkChangeBatch(events: [], cursor: "ti:1", headRev: 2480))
        }
        let owner = try await persistence.fetchInkSyncState().ownerKey ?? ""
        UserDefaults.standard.removeObject(forKey: ShpindexInkSyncClient.teamMarkKeyPrefix + owner)
        UserDefaults.standard.removeObject(forKey: ShpindexInkSyncClient.teamBaselineIncompleteKey)
        return persistence
    }

    private func client(_ pages: [String], _ persistence: PersistenceActor, lastSync: Date?) -> ShpindexInkSyncClient {
        ShpindexInkSyncClient(
            baseURL: URL(string: "https://sync.example.test")!, bearerToken: "tok",
            transport: RealTeamFeedTransport(pages: pages), store: persistence,
            ownUserId: Self.sara, previousSyncAt: lastSync
        )
    }

    // MARK: - Tests

    @Test("First pull after the update announces teammate notes made since the last sync")
    func firstPullAfterUpdateAnnounces() async throws {
        let persistence = try await makeUpdatedPhone()
        let lastSync = try #require(ShpindexWireDate.parse(Self.lastSyncBeforeUpdate))
        _ = try await client([Self.eliPage], persistence, lastSync: lastSync).pullTeamChanges()
        let entries = await persistence.fetchUpdateEntries()
        #expect(entries.map(\.kind) == [.teamAnnotations])
        #expect(entries.first?.title == "The Broken Earth (Book 1-3)")
        #expect(entries.first?.detail == "eli highlighted 3 passages")
    }

    @Test("Notes Sara already pulled before her last sync stay quiet after the update")
    func notesBeforeLastSyncStayQuiet() async throws {
        let persistence = try await makeUpdatedPhone()
        let lastSync = try #require(ShpindexWireDate.parse("2026-12-19T22:00:00Z"))
        _ = try await client([Self.eliPage], persistence, lastSync: lastSync).pullTeamChanges()
        #expect(await persistence.fetchUpdateEntries().isEmpty)
    }

    @Test("Never synced before (no last sync) stays the silent baseline, then later notes record")
    func noLastSyncStaysSilentThenRecords() async throws {
        let persistence = try await makeUpdatedPhone()
        let later = Self.page([Self.annotation(kind: "note", note: "n", created: "2099-01-01T00:00:00.000001Z", rev: 2495)], cursor: "ti:3")
        let sync = client([Self.eliPage, later], persistence, lastSync: nil)
        _ = try await sync.pullTeamChanges()
        #expect(await persistence.fetchUpdateEntries().isEmpty)
        _ = try await sync.pullTeamChanges()
        #expect(await persistence.fetchUpdateEntries().map(\.detail) == ["eli added a note"])
    }

    @Test("Once the mark exists, the next note is announced in the server's real time format")
    func steadyStateRealWireFormat() async throws {
        let persistence = try await makeUpdatedPhone()
        let lastSync = try #require(ShpindexWireDate.parse("2026-12-19T22:00:00Z"))
        let next = Self.page(
            [Self.position(rev: 2491),
             Self.annotation(kind: "highlight", note: "hm", created: "2026-12-19T22:30:00.250001+00:00", rev: 2492)],
            cursor: "ti:3")
        let sync = client([Self.eliPage, next], persistence, lastSync: lastSync)
        _ = try await sync.pullTeamChanges()
        _ = try await sync.pullTeamChanges()
        #expect(await persistence.fetchUpdateEntries().map(\.detail) == ["eli highlighted a passage"])
    }

    @Test("A brand-new team feed (no cursor) still baselines silently even with a last sync")
    func joinStillSilent() async throws {
        let persistence = try await makeUpdatedPhone(teamSynced: false)
        #expect(try await persistence.fetchInkSyncState().teamCursor == nil)
        let lastSync = try #require(ShpindexWireDate.parse(Self.lastSyncBeforeUpdate))
        _ = try await client([Self.eliPage], persistence, lastSync: lastSync).pullTeamChanges()
        #expect(await persistence.fetchUpdateEntries().isEmpty)
    }
}
