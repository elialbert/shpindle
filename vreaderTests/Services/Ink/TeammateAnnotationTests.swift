import Foundation
import SwiftData
import Testing
@testable import vreader

@Suite("Teammate annotations (task 0099)")
struct TeammateAnnotationTests {
    static let sara = TeamMember(id: "b", initial: "S", colorSlot: 4)

    static func annotation(
        _ id: String = "a1", user: String = "b", kind: TeammateAnnotation.Kind = .highlight,
        note: String? = nil
    ) -> TeammateAnnotation {
        TeammateAnnotation(
            id: id, userId: user, kind: kind, quote: "a quoted line", note: note, href: "c5.xhtml",
            progression: 0.2, totalProgression: 0.3, page: nil, textBefore: nil, textAfter: nil)
    }

    static func json(_ rows: String, next: String = "null") -> Data {
        Data(#"{"annotations":[\#(rows)],"next_page_token":\#(next)}"#.utf8)
    }

    static let epubRow = #"{"id":"x1","user_id":"b","kind":"highlight","locator":{"href":"/c5.xhtml","locations":{"progression":0.2},"text":{"highlight":"hello there","before":"b","after":"a"}},"total_progression":0.31,"note":null}"#

    // MARK: wire

    @Test func parsesEPUBHighlightAndNote() throws {
        let rows = Self.epubRow + "," + #"{"id":"x2","user_id":"b","kind":"note","note":"why?","locator":{"href":"c6.xhtml","text":{"highlight":"q"}}}"#
        let page = try #require(ShpindexTeamWire.annotations(from: Self.json(rows), fingerprintIsPDF: false))
        #expect(page.items.map(\.id) == ["x1", "x2"])
        #expect(page.items[0].href == "c5.xhtml" && page.items[0].totalProgression == 0.31)
        #expect(page.items[1].kind == .note && page.items[1].note == "why?")
    }

    @Test func parsesPDFPageAndNextToken() throws {
        let row = #"{"id":"p1","user_id":"b","kind":"highlight","locator":{"href":"publication.pdf","locations":{"position":3},"text":{"highlight":"pdf text"}}}"#
        let page = try #require(ShpindexTeamWire.annotations(from: Self.json(row, next: "\"tok\""), fingerprintIsPDF: true))
        #expect(page.items.first?.page == 2 && page.next == "tok")
    }

    @Test func dropsMalformedAndOtherKinds() throws {
        let rows = [
            #"{"id":"a","user_id":"b","kind":"bookmark","locator":{"href":"c.xhtml","text":{"highlight":"q"}}}"#,
            #"{"id":"b","user_id":"b","kind":"highlight","locator":{"href":"c.xhtml"}}"#,
            #"{"id":"c","user_id":"b","kind":"highlight","locator":{"href":"../etc","text":{"highlight":"q"}}}"#,
            #"{"id":"","user_id":"b","kind":"highlight","locator":{"href":"c.xhtml","text":{"highlight":"q"}}}"#,
            #"{"id":"d","user_id":"b","kind":"highlight","locator":{"href":"c.xhtml","text":{"highlight":"   "}}}"#,
            Self.epubRow,
        ].joined(separator: ",")
        let page = try #require(ShpindexTeamWire.annotations(from: Self.json(rows), fingerprintIsPDF: false))
        #expect(page.items.map(\.id) == ["x1"])
        #expect(ShpindexTeamWire.annotations(from: Data("nope".utf8), fingerprintIsPDF: false) == nil)
    }

    @Test func boundsCountAndSizes() throws {
        let big = String(repeating: "x", count: 10_000)
        let row = #"{"id":"big","user_id":"b","kind":"note","note":"\#(big)\#(big)","locator":{"href":"c.xhtml","text":{"highlight":"\#(big)"}}}"#
        let page = try #require(ShpindexTeamWire.annotations(from: Self.json(row), fingerprintIsPDF: false))
        #expect(page.items[0].quote.utf8.count <= ShpindexTeamWire.maxQuoteBytes)
        #expect(page.items[0].note.map { $0.utf8.count <= ShpindexTeamWire.maxNoteBytes } == true)
        let many = (0..<600).map { Self.epubRow.replacingOccurrences(of: "x1", with: "r\($0)") }.joined(separator: ",")
        let capped = try #require(ShpindexTeamWire.annotations(from: Self.json(many), fingerprintIsPDF: false))
        #expect(capped.items.count == ShpindexTeamWire.maxAnnotations)
    }

    // MARK: policy

    @Test func soloUserSeesNothing() {
        let snapshot = TeamPresenceSnapshot(members: [], positions: [], annotations: [Self.annotation()])
        #expect(TeammateAnnotationPolicy.displays(for: snapshot, enabled: true).isEmpty)
        #expect(TeammateAnnotationPolicy.displays(for: .empty, enabled: true).isEmpty)
    }

    @Test func settingOffHidesThem() {
        let snapshot = TeamPresenceSnapshot(members: [Self.sara], positions: [], annotations: [Self.annotation()])
        #expect(TeammateAnnotationPolicy.displays(for: snapshot, enabled: true).count == 1)
        #expect(TeammateAnnotationPolicy.displays(for: snapshot, enabled: false).isEmpty)
    }

    @Test func unknownAuthorIsFiltered() {
        let snapshot = TeamPresenceSnapshot(
            members: [Self.sara], positions: [], annotations: [Self.annotation(user: "ghost")])
        #expect(TeammateAnnotationPolicy.displays(for: snapshot, enabled: true).isEmpty)
    }

    @MainActor @Test func controllerHonoursSettingForDisplays() {
        let defaults = UserDefaults(suiteName: "team-annotations-\(UUID())")!
        defaults.set(false, forKey: TeamPresenceController.enabledKey)
        #expect(TeamPresenceController().annotationDisplays(defaults: defaults).isEmpty)
    }

    // MARK: read-only

    @Test func decorationIdsCanNeverRouteToOwnEditPopover() {
        let item = TeammateAnnotationDisplay(annotation: Self.annotation(), member: Self.sara)
        #expect(item.decorationId.hasPrefix("team:"))
        #expect(UUID(uuidString: item.decorationId) == nil)
        // Even a teammate row whose server id is a valid UUID stays unparseable.
        let uuidRow = TeammateAnnotationDisplay(annotation: Self.annotation(UUID().uuidString), member: Self.sara)
        #expect(UUID(uuidString: uuidRow.decorationId) == nil)
    }

    @Test func cardShowsTextAndAuthorOnly() {
        let item = TeammateAnnotationDisplay(annotation: Self.annotation(kind: .note, note: "my note"), member: Self.sara)
        let content = TeammateAnnotationCardContent(item)
        #expect(content.quote == "a quoted line" && content.note == "my note" && content.initial == "S")
        // The content type carries no ids or actions: nothing to edit/delete/recolour with.
        let labels = Mirror(reflecting: content).children.compactMap(\.label).sorted()
        #expect(labels == ["authorLabel", "colorSlot", "initial", "note", "quote"])
    }

    @MainActor @Test func ownTapRecencyWindow() {
        OwnHighlightTapRecency.reset()
        #expect(!OwnHighlightTapRecency.tappedRecently())
        OwnHighlightTapRecency.noteTap()
        #expect(OwnHighlightTapRecency.tappedRecently())
        OwnHighlightTapRecency.reset()
        #expect(!OwnHighlightTapRecency.tappedRecently())
    }

    // MARK: cache

    @Test func cacheRoundTripsAndRejectsGarbage() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tac-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = TeamAnnotationCache(directory: dir)
        #expect(cache.load(bookId: "book/1") == nil)
        let entry = TeamAnnotationCache.Entry(members: [Self.sara], annotations: [Self.annotation()])
        cache.save(entry, bookId: "book/1")
        #expect(cache.load(bookId: "book/1") == entry)
        try Data("garbage".utf8).write(to: dir.appendingPathComponent("other.json"))
        #expect(cache.load(bookId: "other") == nil)
    }
}

actor AnnotationCalls {
    var fail = false
    var saved: [TeamAnnotationCache.Entry] = []
    func setFail(_ value: Bool) { fail = value }
    func save(_ entry: TeamAnnotationCache.Entry) { saved.append(entry) }
}

@MainActor
@Suite("Teammate annotation polling (task 0099)")
struct TeammateAnnotationPollingTests {
    static let sara = TeamAnnotationTestSupport.sara

    func model(
        _ calls: AnnotationCalls, members: [TeamMember], cached: TeamAnnotationCache.Entry? = nil
    ) -> ShpindexTeamPresenceModel {
        ShpindexTeamPresenceModel(source: .init(
            members: { members },
            positions: { [] },
            annotations: {
                if await calls.fail { throw ShpindexSyncError.invalidHTTPResponse }
                return [TeammateAnnotationTests.annotation()]
            },
            loadCache: { cached },
            saveCache: { entry in Task { await calls.save(entry) } }))
    }

    @Test func pollFetchesAndCaches() async {
        let calls = AnnotationCalls()
        let model = model(calls, members: [Self.sara])
        await model.pollOnce()
        #expect(model.snapshot.annotations.count == 1)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await calls.saved.count == 1)
    }

    @Test func offlineKeepsLastCopyWithoutClearing() async {
        let calls = AnnotationCalls()
        let model = model(calls, members: [Self.sara])
        await model.pollOnce()
        await calls.setFail(true)
        await model.pollOnce()
        #expect(model.snapshot.annotations.count == 1)
    }

    @Test func coldStartOfflineShowsDiskCache() async {
        let calls = AnnotationCalls()
        await calls.setFail(true)
        let cached = TeamAnnotationCache.Entry(members: [Self.sara], annotations: [TeammateAnnotationTests.annotation()])
        let model = model(calls, members: [Self.sara], cached: cached)
        #expect(model.snapshot.annotations.count == 1)
        await model.pollOnce()
        #expect(model.snapshot.annotations.count == 1)
    }

    @Test func soloUserNeverFetchesOrCaches() async {
        let calls = AnnotationCalls()
        let model = model(calls, members: [])
        await model.pollOnce()
        #expect(model.snapshot == .empty)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await calls.saved.isEmpty)
    }

    @Test func pollingNeverWritesTheUsersOwnStore() async throws {
        let container = try ModelContainer(
            for: Schema(SchemaV15.models), configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let calls = AnnotationCalls()
        let model = model(calls, members: [Self.sara])
        await model.pollOnce()
        let context = ModelContext(container)
        #expect(model.snapshot.annotations.count == 1)
        #expect(try context.fetchCount(FetchDescriptor<Highlight>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<AnnotationNote>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<Bookmark>()) == 0)
    }
}

enum TeamAnnotationTestSupport {
    static let sara = TeamMember(id: "b", initial: "S", colorSlot: 4)
}
