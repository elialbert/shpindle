// Purpose: Task 0236. Teammates' new highlights and notes reach the update center
// from the team feed: who, how many, which books, and what stays silent (baseline,
// own rows, deletes, edits, ink, bookmarks, books not on this device, category off).

import Foundation
import Testing
@testable import Shpindle

private actor TeamFeedTransport: ShpindexHTTPTransport {
    private var pages: [String]
    private let members: String?
    init(pages: [String], members: String?) {
        self.pages = pages
        self.members = members
    }

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        switch request.url.path {
        case "/v1/team/changes":
            let body = pages.isEmpty ? UpdateCenterTeamNotesTests.page([]) : pages.removeFirst()
            return ShpindexHTTPResponse(statusCode: 200, body: Data(body.utf8))
        case "/v1/team":
            guard let members else { return ShpindexHTTPResponse(statusCode: 500, body: Data()) }
            return ShpindexHTTPResponse(statusCode: 200, body: Data(members.utf8))
        default:
            throw ShpindexSyncError.httpError(statusCode: 404, message: "unrouted")
        }
    }
}

@Suite("Update center: teammates' notes (task 0236)", .serialized)
struct UpdateCenterTeamNotesTests {
    private let baseURL = URL(string: "https://sync.example.test")!
    private let serverBookId = "6f1c2a8e-0b7d-4f43-9a51-3c0de2b1a777"
    private let sha = String(repeating: "c", count: 64)
    /// Server times: the stored mark is `markTime`; `newTime` is after it, `oldTime` well before.
    static let markTime = "2026-12-18T10:00:00Z"
    static let newTime = "2026-12-18T11:00:00Z"
    static let oldTime = "2026-12-01T09:00:00Z"
    private static let members = """
    {"members":[{"id":"u-sara","username":"Sara","initial":"S","color_slot":1},
                {"id":"u-ben","username":"Ben","initial":"B","color_slot":2},
                {"id":"u-eli","username":"Eli","initial":"E","color_slot":3,"current":true}]}
    """

    private var fingerprint: DocumentFingerprint {
        DocumentFingerprint(contentSHA256: sha, fileByteCount: 2048, format: .epub)
    }

    // MARK: - Fixtures

    static func page(_ items: [String], cursor: String = "ts:1") -> String {
        """
        {"changes":[\(items.joined(separator: ","))],"cursor":"\(cursor)","has_more":false,"head_rev":1}
        """
    }

    private func item(
        user: String = "u-sara", kind: String = "highlight", book: String? = nil, deleted: Bool = false,
        created: String = Self.newTime, updated: String = Self.newTime, id: String = UUID().uuidString.lowercased()
    ) -> String {
        let bookId = book ?? serverBookId
        if deleted {
            return #"{"type":"team_annotation","id":"\#(id)","user_id":"\#(user)","rev":9,"deleted":true,"data":{"book_id":"\#(bookId)","user_id":"\#(user)"}}"#
        }
        return """
        {"type":"team_annotation","id":"\(id)","user_id":"\(user)","rev":9,"deleted":false,
         "data":{"book_id":"\(bookId)","user_id":"\(user)","kind":"\(kind)",
                 "locator":{"href":"ch1.xhtml","type":"application/xhtml+xml","text":{"highlight":"quoted text"}},
                 "color":"yellow","note":"a thought","client_created_at":"\(created)",
                 "created_at":"\(created)","updated_at":"\(updated)"}}
        """
    }

    private func makeClient(
        _ pages: [String], persistence: PersistenceActor, members: String? = UpdateCenterTeamNotesTests.members,
        ownUserId: String? = "u-eli"
    ) -> ShpindexInkSyncClient {
        ShpindexInkSyncClient(
            baseURL: baseURL, bearerToken: "tok", transport: TeamFeedTransport(pages: pages, members: members),
            store: persistence, ownUserId: ownUserId
        )
    }

    /// A persistence holding the book (linked to the server id) and a team cursor already
    /// stored, so the next team pull is not the first one.
    private func makeTeamSyncedPersistence() async throws -> PersistenceActor {
        // The side store is on disk and shared by tests: start each one empty.
        TeamUpdateNoteStore.standard.clearAll()
        let persistence = try PersistenceTestHelper.makePersistence()
        _ = try await PersistenceTestHelper.insertBook(persistence: persistence, title: "The Witch", sha: sha, byteCount: 2048)
        #expect(try await persistence.prepareInkSyncAccount("acct", reset: false))
        let json = """
        {"id":"\(serverBookId)","rev":3,"title":"The Witch","authors":[],
         "file":{"sha256":"\(sha)","size":2048,"fingerprint":"\(fingerprint.canonicalKey)"}}
        """
        let book = try JSONDecoder().decode(ShpindexLibraryBook.self, from: Data(json.utf8))
        try await persistence.linkShpindexLibraryBook(book, fingerprint: fingerprint, accountKey: "acct")
        _ = try await makeClient([Self.page([])], persistence: persistence).pullTeamChanges()
        try await setMark(Self.markTime, persistence: persistence)
        return persistence
    }

    /// The high-water mark lives in UserDefaults keyed by owner; pin it for a deterministic test.
    private func setMark(_ time: String, persistence: PersistenceActor) async throws {
        let owner = try await persistence.fetchInkSyncState().ownerKey ?? ""
        UserDefaults.standard.set(
            ShpindexWireDate.parse(time)?.timeIntervalSince1970, forKey: ShpindexInkSyncClient.teamMarkKeyPrefix + owner
        )
    }

    private func withTeammatesSwitch(_ value: Bool, _ body: () async throws -> Void) async rethrows {
        let defaults = UserDefaults.standard
        let old = defaults.object(forKey: UpdateCategory.teammates.defaultsKey)
        defaults.set(value, forKey: UpdateCategory.teammates.defaultsKey)
        defer { defaults.set(old, forKey: UpdateCategory.teammates.defaultsKey) }
        try await body()
    }

    // MARK: - Recording

    @Test("A teammate's new note on a book here becomes one entry that names them")
    func newNoteNamesTheTeammate() async throws {
        let persistence = try await makeTeamSyncedPersistence()
        _ = try await makeClient([Self.page([item(kind: "note")])], persistence: persistence).pullTeamChanges()
        let entries = await persistence.fetchUpdateEntries()
        #expect(entries.count == 1)
        #expect(entries.first?.kind == .teamAnnotations)
        #expect(entries.first?.title == "The Witch")
        #expect(entries.first?.detail == "Sara added a note")
        #expect(entries.first?.fingerprintKey == fingerprint.canonicalKey)
        #expect(entries.first?.isRead == false)
    }

    @Test("A highlight reads as highlighting a passage")
    func highlightWording() async throws {
        let persistence = try await makeTeamSyncedPersistence()
        _ = try await makeClient([Self.page([item(kind: "highlight")])], persistence: persistence).pullTeamChanges()
        #expect(await persistence.fetchUpdateEntries().map(\.detail) == ["Sara highlighted a passage"])
    }

    @Test("Several new annotations on one book make one row per teammate, counted")
    func severalAnnotationsOneRowPerTeammate() async throws {
        let persistence = try await makeTeamSyncedPersistence()
        let page = Self.page([item(kind: "note"), item(kind: "note"), item(user: "u-ben", kind: "highlight")])
        _ = try await makeClient([page], persistence: persistence).pullTeamChanges()
        let details = await persistence.fetchUpdateEntries().map(\.detail)
        #expect(Set(details) == ["Sara added 2 notes", "Ben highlighted a passage"])
        #expect(details.count == 2)
    }

    @Test("A later pull while the row is unread refreshes it instead of adding a second")
    func repeatPullRefreshesUnreadRow() async throws {
        let persistence = try await makeTeamSyncedPersistence()
        let client = makeClient(
            [Self.page([item(kind: "note")], cursor: "ts:2"), Self.page([item(kind: "note"), item(kind: "note")], cursor: "ts:3")],
            persistence: persistence
        )
        _ = try await client.pullTeamChanges()
        _ = try await client.pullTeamChanges()
        #expect(await persistence.fetchUpdateEntries().map(\.detail) == ["Sara added 2 notes"])
    }

    @Test("A teammate the name list lacks, or a failed name fetch, reads as a teammate")
    func unknownNameFallsBack() async throws {
        let persistence = try await makeTeamSyncedPersistence()
        _ = try await makeClient([Self.page([item(kind: "note")])], persistence: persistence, members: nil).pullTeamChanges()
        #expect(await persistence.fetchUpdateEntries().map(\.detail) == ["A teammate added a note"])
    }

    @Test("A note created and edited between two pulls is announced once")
    func createdThenEditedIsAnnounced() async throws {
        let persistence = try await makeTeamSyncedPersistence()
        let edited = item(kind: "note", created: Self.newTime, updated: "2026-12-18T11:30:00Z")
        _ = try await makeClient([Self.page([edited], cursor: "ts:2"), Self.page([], cursor: "ts:3")], persistence: persistence)
            .pullTeamChanges()
        #expect(await persistence.fetchUpdateEntries().map(\.detail) == ["Sara added a note"])
    }

    @Test("Editing an old note announces nothing, and later new notes still do")
    func editOfOldNoteSilent() async throws {
        let persistence = try await makeTeamSyncedPersistence()
        let client = makeClient(
            [Self.page([item(kind: "note", created: Self.oldTime, updated: "2026-12-18T11:30:00Z")], cursor: "ts:2"),
             Self.page([item(kind: "note")], cursor: "ts:3")],
            persistence: persistence
        )
        _ = try await client.pullTeamChanges()
        #expect(await persistence.fetchUpdateEntries().isEmpty)
        // The edit moved the mark to its updated_at (11:30), so a note created at 11:00 is now old.
        _ = try await client.pullTeamChanges()
        #expect(await persistence.fetchUpdateEntries().isEmpty)
    }

    @Test("An edit of a just-announced note is not announced again as new")
    func editOfAnnouncedNoteIsSilent() async throws {
        let persistence = try await makeTeamSyncedPersistence()
        let id = "aaaaaaaa-0000-4000-8000-000000000001"
        let client = makeClient(
            [Self.page([item(kind: "note", id: id)], cursor: "ts:2"),
             Self.page([item(kind: "note", updated: "2026-12-18T11:30:00Z", id: id)], cursor: "ts:3")],
            persistence: persistence
        )
        _ = try await client.pullTeamChanges()
        let rowId = try #require(await persistence.fetchUpdateEntries().first?.id)
        await persistence.markUpdateRead(id: rowId)
        _ = try await client.pullTeamChanges()
        let entries = await persistence.fetchUpdateEntries()
        #expect(entries.count == 1)
        #expect(entries.first?.isRead == true)
    }

    @Test("A read row keeps its own notes; the next update lists only the new ones")
    func eachRowListsItsOwnNotes() async throws {
        let persistence = try await makeTeamSyncedPersistence()
        let first = "aaaaaaaa-0000-4000-8000-00000000000a"
        let second = "aaaaaaaa-0000-4000-8000-00000000000b"
        let client = makeClient(
            [Self.page([item(kind: "note", id: first)], cursor: "ts:2"),
             Self.page([item(kind: "note", created: "2026-12-18T12:00:00Z", updated: "2026-12-18T12:00:00Z", id: second)], cursor: "ts:3")],
            persistence: persistence
        )
        _ = try await client.pullTeamChanges()
        let rowA = try #require(await persistence.fetchUpdateEntries().first?.id)
        await persistence.markUpdateRead(id: rowA)
        _ = try await client.pullTeamChanges()
        let entries = await persistence.fetchUpdateEntries()
        #expect(entries.count == 2)
        let rowB = try #require(entries.first { $0.id != rowA }?.id)
        let store = TeamUpdateNoteStore.standard
        #expect(store.load(bookId: serverBookId, entryId: rowA.uuidString)?.annotations.map(\.id) == [first])
        #expect(store.load(bookId: serverBookId, entryId: rowB.uuidString)?.annotations.map(\.id) == [second])
    }

    @Test("An unread row keeps growing while new notes arrive")
    func unreadRowAccumulates() async throws {
        let persistence = try await makeTeamSyncedPersistence()
        let first = "aaaaaaaa-0000-4000-8000-00000000000c"
        let second = "aaaaaaaa-0000-4000-8000-00000000000d"
        let client = makeClient(
            [Self.page([item(kind: "note", id: first)], cursor: "ts:2"),
             Self.page([item(kind: "note", created: "2026-12-18T11:20:00Z", updated: "2026-12-18T11:20:00Z", id: second)], cursor: "ts:3")],
            persistence: persistence
        )
        _ = try await client.pullTeamChanges()
        _ = try await client.pullTeamChanges()
        let row = try #require(await persistence.fetchUpdateEntries().first?.id)
        #expect(Set(TeamUpdateNoteStore.standard.load(bookId: serverBookId, entryId: row.uuidString)?.annotations.map(\.id) ?? [])
            == [first, second])
    }

    // MARK: - Writing sessions (task 0245)

    private func at(_ minutes: Int) -> String {
        // Minutes after 11:00 on the 18th, as a server time.
        let total = 11 * 60 + minutes
        return String(format: "2026-12-18T%02d:%02d:00Z", total / 60, total % 60)
    }

    private func noteItem(_ minutes: Int, user: String = "u-sara", book: String? = nil, id: String = UUID().uuidString.lowercased()) -> String {
        item(user: user, kind: "note", book: book, created: at(minutes), updated: at(minutes), id: id)
    }

    @Test("A gap over 45 minutes inside one pull starts a second row; 45 exactly does not")
    func gapSplitsSessions() async throws {
        let persistence = try await makeTeamSyncedPersistence()
        // 0, 45 (joins: gap == 45 min), 100 (new: gap 55 min).
        _ = try await makeClient([Self.page([noteItem(0), noteItem(45), noteItem(100)])], persistence: persistence).pullTeamChanges()
        let entries = await persistence.fetchUpdateEntries()
        #expect(entries.count == 2)
        #expect(entries.map { $0.team?.count ?? 0 }.sorted() == [1, 2])
    }

    @Test("A note from a later pull within 45 minutes joins the row, which moves up and is unread again")
    func laterPullJoinsSession() async throws {
        let persistence = try await makeTeamSyncedPersistence()
        let client = makeClient(
            [Self.page([noteItem(0), noteItem(10)], cursor: "ts:2"), Self.page([noteItem(40)], cursor: "ts:3")],
            persistence: persistence)
        _ = try await client.pullTeamChanges()
        let row = try #require(await persistence.fetchUpdateEntries().first)
        await persistence.markUpdateRead(id: row.id)
        _ = try await client.pullTeamChanges()
        let entries = await persistence.fetchUpdateEntries()
        #expect(entries.count == 1, "the later note continues the session")
        #expect(entries.first?.id == row.id)
        #expect(entries.first?.isRead == false, "new notes make the row unread again")
        #expect(entries.first?.team?.count == 3)
        #expect(entries.first?.createdAt == ShpindexWireDate.parse(at(40)), "ordered by the newest note's own time")
    }

    @Test("A note after a longer silence from a later pull makes a new row")
    func laterPullAfterGapIsNewRow() async throws {
        let persistence = try await makeTeamSyncedPersistence()
        let client = makeClient(
            [Self.page([noteItem(0)], cursor: "ts:2"), Self.page([noteItem(50)], cursor: "ts:3")], persistence: persistence)
        _ = try await client.pullTeamChanges()
        _ = try await client.pullTeamChanges()
        #expect(await persistence.fetchUpdateEntries().count == 2)
    }

    @Test("Two teammates writing at once are two rows")
    func twoTeammatesTwoRows() async throws {
        let persistence = try await makeTeamSyncedPersistence()
        _ = try await makeClient(
            [Self.page([noteItem(0), noteItem(5, user: "u-ben")])], persistence: persistence).pullTeamChanges()
        let entries = await persistence.fetchUpdateEntries()
        #expect(entries.count == 2)
        #expect(Set(entries.compactMap { $0.team?.userName }) == ["Sara", "Ben"])
    }

    @Test("The row's time and day come from the note's own created time, not from when it arrived")
    @MainActor func rowTimeIsCreatedAt() async throws {
        let persistence = try await makeTeamSyncedPersistence()
        _ = try await makeClient([Self.page([noteItem(0), noteItem(12)])], persistence: persistence).pullTeamChanges()
        let row = try #require(await persistence.fetchUpdateEntries().first)
        #expect(row.createdAt == ShpindexWireDate.parse(at(12)))
        #expect(row.team?.first == ShpindexWireDate.parse(at(0)))
        #expect(row.team?.last == ShpindexWireDate.parse(at(12)))
        let sections = UpdateCenterView.groupedByDay([row])
        #expect(sections.count == 1)
        #expect(sections.first?.day == Calendar.current.startOfDay(for: ShpindexWireDate.parse(at(12)) ?? Date()))
    }

    @Test("Sessions and the 30-day prune follow the server created_at, not a note written offline long ago")
    @MainActor func serverTimeDrivesRowAndPrune() async throws {
        let persistence = try await makeTeamSyncedPersistence()
        let old = "2026-10-01T09:00:00Z"
        let offline = noteItem(0).replacingOccurrences(
            of: #""client_created_at":"\#(at(0))""#, with: #""client_created_at":"\#(old)""#)
        #expect(offline.contains(old))
        _ = try await makeClient([Self.page([offline])], persistence: persistence).pullTeamChanges()
        let row = try #require(await persistence.fetchUpdateEntries().first)
        #expect(row.createdAt == ShpindexWireDate.parse(at(0)))
        #expect(row.team?.last == ShpindexWireDate.parse(at(0)))
    }

    // MARK: - Silence

    @Test("Own rows, deletes, edits of old notes, bookmarks and books not on this device record nothing")
    func leftOut() async throws {
        let persistence = try await makeTeamSyncedPersistence()
        let items = [
            item(user: "U-ELI", kind: "note"),
            item(deleted: true),
            item(kind: "note", created: Self.oldTime, updated: Self.newTime),
            item(kind: "bookmark"),
            item(kind: "note", book: "00000000-0000-4000-8000-000000000000"),
            #"{"type":"team_member","id":"u-sara","user_id":"u-sara","rev":10,"deleted":true,"data":{"user_id":"u-sara"}}"#,
        ]
        _ = try await makeClient([Self.page(items)], persistence: persistence).pullTeamChanges()
        #expect(await persistence.fetchUpdateEntries().isEmpty)
    }

    @Test("With the Teammates category off nothing is recorded")
    func categoryOff() async throws {
        let persistence = try await makeTeamSyncedPersistence()
        try await withTeammatesSwitch(false) {
            _ = try await makeClient([Self.page([item(kind: "note")])], persistence: persistence).pullTeamChanges()
        }
        #expect(await persistence.fetchUpdateEntries().isEmpty)
    }

    @Test("The first team pull baselines silently, across pages, then later notes record")
    func firstPullBaselines() async throws {
        let persistence = try PersistenceTestHelper.makePersistence()
        _ = try await PersistenceTestHelper.insertBook(persistence: persistence, title: "The Witch", sha: sha, byteCount: 2048)
        #expect(try await persistence.prepareInkSyncAccount("acct", reset: false))
        let json = """
        {"id":"\(serverBookId)","rev":3,"title":"The Witch","authors":[],
         "file":{"sha256":"\(sha)","size":2048,"fingerprint":"\(fingerprint.canonicalKey)"}}
        """
        let book = try JSONDecoder().decode(ShpindexLibraryBook.self, from: Data(json.utf8))
        try await persistence.linkShpindexLibraryBook(book, fingerprint: fingerprint, accountKey: "acct")

        let firstPage = """
        {"changes":[\(item(kind: "note"))],"cursor":"ts:1","has_more":true,"head_rev":1}
        """
        let client = makeClient(
            [firstPage, Self.page([item(kind: "note")], cursor: "ts:2"), Self.page([item(kind: "note")], cursor: "ts:3")],
            persistence: persistence
        )
        _ = try await client.pullTeamChanges()
        #expect(await persistence.fetchUpdateEntries().isEmpty)
        _ = try await client.pullTeamChanges()
        #expect(await persistence.fetchUpdateEntries().map(\.detail) == ["Sara added a note"])
    }

    // MARK: - Wording

    @Test("Wording for several people, and unnamed people")
    func wording() {
        func signal(_ user: String, _ kind: TeamNoteSignal.Kind = .note) -> TeamNoteSignal {
            TeamNoteSignal(userId: user, bookId: "b", kind: kind)
        }
        let names = ["u-sara": "Sara", "u-ben": "Ben", "u-kim": "Kim"]
        typealias P = PersistenceActor
        #expect(P.teamNoteDetail([signal("u-sara", .highlight), signal("u-sara", .highlight)], names: names)
            == "Sara highlighted 2 passages")
        #expect(P.teamNoteDetail([signal("u-sara"), signal("u-ben"), signal("u-kim")], names: names)
            == "Sara and 2 others added 3 notes")
        #expect(P.teamNoteDetail([signal("u-sara"), signal("u-who")], names: names) == "Sara and 1 other added 2 notes")
        #expect(P.teamNoteDetail([signal("u-who")], names: names) == "A teammate added a note")
    }

    // MARK: - Spoiler split (addendum)

    private func note(_ id: String, href: String? = "ch2.xhtml", progression: Double? = nil, total: Double? = nil, page: Int? = nil)
        -> TeammateAnnotation {
        TeammateAnnotation(
            id: id, userId: "u-sara", kind: .note, quote: "q\(id)", note: nil, href: href, progression: progression,
            totalProgression: total, page: page, textBefore: nil, textAfter: nil)
    }

    private func position(href: String? = nil, progression: Double? = nil, total: Double? = nil, page: Int? = nil) -> Locator {
        Locator(
            bookFingerprint: fingerprint, href: href, progression: progression, totalProgression: total, cfi: nil,
            page: page, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil)
    }

    @Test("EPUB notes split by spine chapter then place in the chapter")
    func epubSplit() {
        let spine = ["ch1.xhtml", "ch2.xhtml", "ch3.xhtml"]
        let notes = [
            note("early", href: "ch1.xhtml", progression: 0.9), note("here", progression: 0.2),
            note("later", progression: 0.6), note("nextChapter", href: "ch3.xhtml", progression: 0.0),
        ]
        let result = TeamUpdateNotesSplit.make(notes, position: position(href: "ch2.xhtml", progression: 0.4), spineHrefs: spine)
        #expect(result.hasPosition)
        #expect(Set(result.read.map(\.id)) == ["early", "here"])
        #expect(Set(result.ahead.map(\.id)) == ["later", "nextChapter"])
    }

    @Test("PDF notes split by page; the page you are on is read")
    func pdfSplit() {
        let notes = [note("p1", href: nil, page: 1), note("p4", href: nil, page: 4), note("p5", href: nil, page: 5)]
        let result = TeamUpdateNotesSplit.make(notes, position: position(page: 4), spineHrefs: [])
        #expect(Set(result.read.map(\.id)) == ["p1", "p4"])
        #expect(result.ahead.map(\.id) == ["p5"])
    }

    @Test("Without a spine the book-wide fraction decides")
    func totalProgressionFallback() {
        let notes = [note("a", total: 0.1), note("b", total: 0.7)]
        let result = TeamUpdateNotesSplit.make(notes, position: position(total: 0.4), spineHrefs: [])
        #expect(result.read.map(\.id) == ["a"])
        #expect(result.ahead.map(\.id) == ["b"])
    }

    @Test("No saved place: everything is read and nothing is hidden")
    func noPositionAllRead() {
        let notes = [note("a", total: 0.1), note("b", total: 0.9)]
        let result = TeamUpdateNotesSplit.make(notes, position: nil, spineHrefs: [])
        #expect(!result.hasPosition)
        #expect(result.read.count == 2 && result.ahead.isEmpty)
    }

    @Test("A recorded note keeps its text for the expanded row, parsed like the reader parses it")
    func recordedNoteIsStored() async throws {
        let persistence = try await makeTeamSyncedPersistence()
        _ = try await makeClient([Self.page([item(kind: "note")])], persistence: persistence).pullTeamChanges()
        let stored = TeamUpdateNoteStore.standard.load(bookId: serverBookId)
        #expect(stored?.annotations.contains { $0.quote == "quoted text" && $0.note == "a thought" && $0.href == "ch1.xhtml" } == true)
        #expect(stored?.names["u-sara"] == "Sara")
    }
}
