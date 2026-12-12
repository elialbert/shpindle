import Testing
import Foundation
@testable import Shpindle

@Suite("MergedAnnotationList (0164)")
struct MergedAnnotationListTests {
    private let fp = DocumentFingerprint(
        contentSHA256: String(repeating: "b", count: 64), fileByteCount: 10, format: .epub)

    private func locator(total: Double?, page: Int? = nil, href: String = "ch1.xhtml", progression: Double? = 0.1) -> Locator {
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
                        href: String = "ch1.xhtml", progression: Double? = 0.1)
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

    // MARK: Spine order (task 0166)

    private func mineAt(_ href: String, _ progression: Double, total: Double? = nil) -> HighlightRecord {
        makeHighlightRecord(locator: locator(total: total, href: href, progression: progression))
    }

    @Test func withoutBookProgressRowsFollowTheSpineAndTheirPlaceInTheChapter() {
        // Yours are stored OPF-relative, teammates' container-relative; nobody has book progress.
        let spine = ["OEBPS/front.xhtml", "OEBPS/text/ch1.xhtml", "OEBPS/text/ch2.xhtml"]
        let front = mineAt("front.xhtml", 0.5), lateCh2 = mineAt("text/ch2.xhtml", 0.1)
        let result = MergedAnnotationList.rows(
            highlights: [lateCh2, front], annotations: [],
            teammates: [theirs("ch2", total: nil, href: "OEBPS/text/ch2.xhtml", progression: 0.5),
                        theirs("ch1", total: nil, href: "OEBPS/text/ch1.xhtml", progression: 0.9)],
            filter: .all, person: .all, presenceEnabled: true, spineHrefs: spine)
        #expect(result == [.own(.highlight(front)), .teammate(theirs("ch1", total: nil, href: "OEBPS/text/ch1.xhtml", progression: 0.9)),
                           .own(.highlight(lateCh2)),
                           .teammate(theirs("ch2", total: nil, href: "OEBPS/text/ch2.xhtml", progression: 0.5))])
    }

    @Test func aLongChapterIsNotSquashedIntoAGuess() {
        // Chapter 1 is most of the book: chapter 2 starts at 0.9. Yours is late in
        // chapter 1 with no book progress; it still comes before chapter 2.
        let spine = ["OEBPS/ch1.xhtml", "OEBPS/ch2.xhtml"]
        let mine = mineAt("ch1.xhtml", 0.95)
        let result = MergedAnnotationList.rows(
            highlights: [mine], annotations: [],
            teammates: [theirs("a", total: 0.91, href: "OEBPS/ch2.xhtml", progression: 0.1),
                        theirs("b", total: 0.45, href: "OEBPS/ch1.xhtml", progression: 0.5),
                        theirs("d", total: 0.54, href: "OEBPS/ch1.xhtml", progression: 0.6)],
            filter: .all, person: .all, presenceEnabled: true, spineHrefs: spine)
        #expect(ids(result) == ["b", "d", "own", "a"])
    }

    @Test func totalOnlyRowsShareTheChapterScaleWithPlacedRows() {
        // Chapter 1 is 90% of the book. Total 0.45 with no place would key 0.9 on a
        // total * spine.count scale and pass the row at total 0.54 / place 0.6.
        let spine = ["OEBPS/ch1.xhtml", "OEBPS/ch2.xhtml"]
        let result = MergedAnnotationList.rows(
            highlights: [], annotations: [],
            teammates: [theirs("placed", total: 0.54, href: "OEBPS/ch1.xhtml", progression: 0.6),
                        theirs("totalOnly", total: 0.45, href: "OEBPS/ch1.xhtml", progression: nil),
                        theirs("after", total: 0.72, href: "OEBPS/ch1.xhtml", progression: nil)],
            filter: .all, person: .all, presenceEnabled: true, spineHrefs: spine)
        #expect(ids(result) == ["totalOnly", "placed", "after"])
    }

    @Test func totalOnlyExtrapolatesOnTheChaptersOwnScale() {
        // Review: ch1 is 90% of the book, so total 0.72 is place 0.8, after a
        // local-only row at 0.78 (stored with no book progress).
        let spine = ["OEBPS/ch1.xhtml", "OEBPS/ch2.xhtml"]
        let localOnly = makeHighlightRecord(locator: locator(total: nil, href: "ch1.xhtml", progression: 0.78))
        let result = MergedAnnotationList.rows(
            highlights: [localOnly], annotations: [],
            teammates: [theirs("anchor", total: 0.54, href: "OEBPS/ch1.xhtml", progression: 0.6),
                        theirs("totalOnly", total: 0.72, href: "OEBPS/ch1.xhtml", progression: nil),
                        theirs("next", total: 0.91, href: "OEBPS/ch2.xhtml", progression: 0.1)],
            filter: .all, person: .all, presenceEnabled: true, spineHrefs: spine)
        #expect(ids(result) == ["anchor", "own", "totalOnly", "next"])
    }

    @Test func totalOnlyBeforeTheFirstAnchorKeepsTheChapterSlope() {
        // Two anchors give slope 1/0.9 (start 0.0). Total 0.09 is place 0.1, which is
        // after a local-only row at 0.05 and before one at 0.15.
        let spine = ["OEBPS/ch1.xhtml", "OEBPS/ch2.xhtml"]
        let early = makeHighlightRecord(locator: locator(total: nil, href: "ch1.xhtml", progression: 0.05))
        let late = makeHighlightRecord(locator: locator(total: nil, href: "ch1.xhtml", progression: 0.15))
        let result = MergedAnnotationList.rows(
            highlights: [early, late], annotations: [],
            teammates: [theirs("a1", total: 0.18, href: "OEBPS/ch1.xhtml", progression: 0.2),
                        theirs("a2", total: 0.63, href: "OEBPS/ch1.xhtml", progression: 0.7),
                        theirs("totalOnly", total: 0.09, href: "OEBPS/ch1.xhtml", progression: nil)],
            filter: .all, person: .all, presenceEnabled: true, spineHrefs: spine)
        #expect(ids(result) == ["own", "totalOnly", "own", "a1", "a2"])
    }

    @Test func totalOnlyBeforeTheFirstAnchorInAChapterThatStartsMidBook() {
        // Anchors (0.4, 0.2) and (0.65, 0.7): slope 2, so total 0.35 is place 0.1.
        // Scaling through the book's 0 would put it at 0.175, after the 0.15 row.
        let spine = ["OEBPS/ch0.xhtml", "OEBPS/ch1.xhtml"]
        let early = makeHighlightRecord(locator: locator(total: nil, href: "ch1.xhtml", progression: 0.05))
        let late = makeHighlightRecord(locator: locator(total: nil, href: "ch1.xhtml", progression: 0.15))
        let result = MergedAnnotationList.rows(
            highlights: [early, late], annotations: [],
            teammates: [theirs("a1", total: 0.4, href: "OEBPS/ch1.xhtml", progression: 0.2),
                        theirs("a2", total: 0.65, href: "OEBPS/ch1.xhtml", progression: 0.7),
                        theirs("totalOnly", total: 0.35, href: "OEBPS/ch1.xhtml", progression: nil)],
            filter: .all, person: .all, presenceEnabled: true, spineHrefs: spine)
        #expect(ids(result) == ["own", "totalOnly", "own", "a1", "a2"])
    }

    @Test func sameFileNameInTwoFoldersIsNotOneChapter() {
        let spine = ["OEBPS/a/ch.xhtml", "OEBPS/b/ch.xhtml"]
        let result = MergedAnnotationList.rows(
            highlights: [], annotations: [],
            teammates: [theirs("first", total: nil, href: "OEBPS/b/ch.xhtml", progression: 0.1),
                        theirs("second", total: nil, href: "OEBPS/a/ch.xhtml", progression: 0.9)],
            filter: .all, person: .all, presenceEnabled: true, spineHrefs: spine)
        #expect(ids(result) == ["second", "first"])
    }

    @Test func encodedHrefsAndFragmentsFindTheirChapter() {
        let spine = ["OEBPS/chapter%201.xhtml", "OEBPS/chapter%202.xhtml"]
        let index = MergedAnnotationList.SpineIndex(spine)
        #expect(index.index(of: "chapter 2.xhtml#p4") == 1)
        #expect(index.index(of: "OEBPS/chapter%201.xhtml") == 0)
        #expect(index.index(of: "missing.xhtml") == nil)
        #expect(MergedAnnotationList.SpineIndex(["a/ch.xhtml", "b/ch.xhtml"]).index(of: "ch.xhtml") == nil)
    }

    @Test func aChapterOutsideTheSpineUsesBookProgressOnTheSpineScale() {
        let spine = ["OEBPS/ch1.xhtml", "OEBPS/ch2.xhtml", "OEBPS/ch3.xhtml", "OEBPS/ch4.xhtml"]
        let mine = mineAt("ch3.xhtml", 0.5)
        let result = MergedAnnotationList.rows(
            highlights: [mine], annotations: [],
            teammates: [theirs("late", total: 0.9, href: "OEBPS/unknown.xhtml"),
                        theirs("early", total: 0.3, href: "OEBPS/unknown.xhtml")],
            filter: .all, person: .all, presenceEnabled: true, spineHrefs: spine)
        #expect(ids(result) == ["early", "own", "late"])
    }

    @Test func aRowWithOnlyBookProgressKeepsItsBookOrder() {
        // Review round 1: no place in the chapter must not mean "chapter start".
        let spine = ["OEBPS/ch1.xhtml"]
        let onlyTotal = makeHighlightRecord(locator: locator(total: 0.8, href: "ch1.xhtml", progression: nil))
        let result = MergedAnnotationList.rows(
            highlights: [onlyTotal], annotations: [],
            teammates: [theirs("both", total: 0.2, href: "OEBPS/ch1.xhtml", progression: 0.2),
                        theirs("late", total: 0.9, href: "OEBPS/ch1.xhtml", progression: 0.9)],
            filter: .all, person: .all, presenceEnabled: true, spineHrefs: spine)
        #expect(ids(result) == ["both", "own", "late"])
        let noSpine = rows([onlyTotal], [theirs("both", total: 0.2, progression: 0.2)])
        #expect(ids(noSpine) == ["both", "own"])
    }

    @Test func onlyBookProgressStaysInsideItsChapter() {
        // Book progress says chapter 1, the href says chapter 2: the href wins.
        let spine = ["OEBPS/ch1.xhtml", "OEBPS/ch2.xhtml"]
        let result = MergedAnnotationList.rows(
            highlights: [], annotations: [],
            teammates: [theirs("ch2", total: 0.1, href: "OEBPS/ch2.xhtml", progression: nil),
                        theirs("ch1", total: 0.4, href: "OEBPS/ch1.xhtml", progression: 0.9)],
            filter: .all, person: .all, presenceEnabled: true, spineHrefs: spine)
        #expect(ids(result) == ["ch1", "ch2"])
    }

    @Test func withoutASpineMissingBookProgressSortsLast() {
        let noProgress = mineAt("ch1.xhtml", 0.1)
        let result = rows([noProgress], [theirs("a", total: 0.45), theirs("c", total: 0.05)])
        #expect(ids(result) == ["c", "a", "own"])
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
