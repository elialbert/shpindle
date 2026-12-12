import Testing
import Foundation
@testable import vreader

@Suite("MergedAnnotationList (0164)")
struct MergedAnnotationListTests {
    private let fp = DocumentFingerprint(
        contentSHA256: String(repeating: "b", count: 64), fileByteCount: 10, format: .epub)

    private func locator(total: Double?, page: Int? = nil, href: String = "ch1.xhtml", progression: Double = 0.1) -> Locator {
        Locator(bookFingerprint: fp, href: href, progression: progression, totalProgression: total,
                cfi: nil, page: page, charOffsetUTF16: nil, charRangeStartUTF16: nil,
                charRangeEndUTF16: nil, textQuote: nil, textContextBefore: nil, textContextAfter: nil)
    }

    private func mine(total: Double?, note: String? = nil, age: TimeInterval = 0, page: Int? = nil)
        -> HighlightRecord {
        makeHighlightRecord(locator: locator(total: total, page: page), note: note,
                            createdAt: Date(timeIntervalSince1970: 1_700_000_000 + age))
    }

    private func theirs(_ id: String, user: String = "u1", kind: TeammateAnnotation.Kind = .highlight,
                        note: String? = nil, total: Double?, page: Int? = nil,
                        href: String = "ch1.xhtml", progression: Double = 0.1)
        -> TeammateAnnotationDisplay {
        let member = TeamMember(id: user, initial: String(user.prefix(1)).uppercased(), colorSlot: 1,
                                username: user)
        let a = TeammateAnnotation(id: id, userId: user, kind: kind, quote: "q \(id)", note: note,
                                   href: href, progression: progression, totalProgression: total,
                                   page: page, textBefore: nil, textAfter: nil)
        return TeammateAnnotationDisplay(annotation: a, member: member)
    }

    private func ids(_ rows: [MergedListRow]) -> [String] {
        rows.map { row in
            switch row {
            case .own(let item): return "own"
            case .teammate(let d): return d.annotation.id
            }
        }
    }

    private func rows(_ h: [HighlightRecord], _ t: [TeammateAnnotationDisplay],
                      filter: HighlightsSheetFilter = .all, person: TeamListPerson = .all,
                      presence: Bool = true) -> [MergedListRow] {
        MergedAnnotationList.rows(highlights: h, annotations: [], teammates: t, filter: filter,
                                  person: person, presenceEnabled: presence)
    }

    @Test func noTeammatesKeepsNewestFirst() {
        let old = mine(total: 0.1, age: 0), new = mine(total: 0.9, age: 100)
        let result = rows([old, new], [])
        #expect(result == [.own(.highlight(new)), .own(.highlight(old))])
    }

    @Test func mergedInReadingOrder() {
        let a = mine(total: 0.2), b = mine(total: 0.8)
        let result = rows([b, a], [theirs("x", total: 0.5), theirs("y", total: 0.9)])
        #expect(ids(result) == ["own", "x", "own", "y"])
    }

    @Test func unknownPositionSortsLast() {
        let unknown = makeHighlightRecord(locator: locator(total: nil, href: "elsewhere.xhtml"))
        let result = rows([unknown], [theirs("x", total: 0.5)])
        #expect(ids(result) == ["x", "own"])
    }

    @Test func missingBookProgressFallsBackToItsChapterPlace() {
        // Chapter 1 spans 0...0.5, chapter 2 starts at 0.5. Yours has no book progress.
        let early = makeHighlightRecord(locator: locator(total: nil, href: "ch1.xhtml", progression: 0.9))
        let late = makeHighlightRecord(locator: locator(total: nil, href: "ch2.xhtml", progression: 0.1))
        let result = rows([late, early], [
            theirs("a", total: 0.45), theirs("b", total: 0.55, href: "ch2.xhtml", progression: 0.2),
            theirs("c", total: 0.05)])
        #expect(ids(result) == ["c", "own", "a", "own", "b"])
        #expect(result[1] == .own(.highlight(early)) && result[3] == .own(.highlight(late)))
    }

    @Test func pdfOrdersByPage() {
        let result = rows([mine(total: nil, page: 5)],
                          [theirs("x", total: nil, page: 2), theirs("y", total: nil, page: 9)])
        #expect(ids(result) == ["x", "own", "y"])
    }

    @Test func mineHidesTeammates() {
        let result = rows([mine(total: 0.2)], [theirs("x", total: 0.5)], person: .mine)
        #expect(ids(result) == ["own"])
    }

    @Test func oneTeammateHidesYoursAndOthers() {
        let result = rows([mine(total: 0.2)],
                          [theirs("x", user: "u1", total: 0.5), theirs("y", user: "u2", total: 0.6)],
                          person: .teammate("u2"))
        #expect(ids(result) == ["y"])
    }

    @Test func presenceOffHidesTeammateRows() {
        let result = rows([mine(total: 0.2)], [theirs("x", total: 0.5)], person: .teammate("u1"),
                          presence: false)
        #expect(ids(result) == ["own"])
    }

    @Test func vanishedTeammateFallsBackToAll() {
        #expect(MergedAnnotationList.resolved(.teammate("gone"), teammates: []) == .all)
        #expect(MergedAnnotationList.resolved(.mine, teammates: []) == .mine)
    }

    @Test func filtersApplyToTeammateRows() {
        let hl = theirs("h", total: 0.1)
        let noteKind = theirs("n", kind: .note, note: "hi", total: 0.2)
        let hlWithNote = theirs("hn", note: "yo", total: 0.3)
        let all = [hl, noteKind, hlWithNote]
        #expect(ids(rows([], all, filter: .highlights)) == ["h", "hn"])
        #expect(ids(rows([], all, filter: .notes)) == ["n", "hn"])
        #expect(rows([], all, filter: .bookmarks).isEmpty)
    }

    @Test func countsFollowPersonAndPresence() {
        let h = [mine(total: 0.2, note: "n")]
        let t = [theirs("x", total: 0.5), theirs("y", kind: .note, note: "z", total: 0.6)]
        let all = MergedAnnotationList.counts(highlights: h, annotations: [], teammates: t,
                                              person: .all, presenceEnabled: true)
        #expect(all[.all] == 3 && all[.highlights] == 2 && all[.notes] == 2 && all[.bookmarks] == 0)
        let off = MergedAnnotationList.counts(highlights: h, annotations: [], teammates: t,
                                              person: .all, presenceEnabled: false)
        #expect(off[.all] == 1)
    }

    @Test func peopleListsEachTeammateOnce() {
        let t = [theirs("a", user: "u1", total: 0.1), theirs("b", user: "u2", total: 0.2),
                 theirs("c", user: "u1", total: 0.3)]
        #expect(MergedAnnotationList.people(in: t).map(\.id) == ["u1", "u2"])
    }

    @Test func teammateRowJumpsToItsSpot() {
        let d = theirs("x", total: 0.4)
        let loc = MergedAnnotationList.jumpLocator(for: d, bookFingerprintKey: fp.canonicalKey)
        #expect(loc?.href == "ch1.xhtml")
        #expect(loc?.totalProgression == 0.4)
        #expect(loc?.textQuote == "q x")
        #expect(MergedAnnotationList.jumpLocator(for: d, bookFingerprintKey: "nonsense") == nil)
    }
}
