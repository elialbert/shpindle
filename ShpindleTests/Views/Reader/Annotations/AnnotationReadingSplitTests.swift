import Testing
import Foundation
@testable import Shpindle

@Suite("AnnotationReadingSplit (0223)")
struct AnnotationReadingSplitTests {
    private let fp = DocumentFingerprint(
        contentSHA256: String(repeating: "c", count: 64), fileByteCount: 10, format: .epub)
    private let spine = ["ch1.xhtml", "ch2.xhtml", "ch3.xhtml"]

    private func here(_ href: String? = "ch2.xhtml", _ p: Double? = 0.5, total: Double? = 0.5,
                      page: Int? = nil) -> Locator {
        Locator(bookFingerprint: fp, href: href, progression: p, totalProgression: total, cfi: nil,
                page: page, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
                textQuote: nil, textContextBefore: nil, textContextAfter: nil)
    }

    private func spot(_ href: String?, _ p: Double?, total: Double? = nil, page: Int? = nil) -> AnnotationSpot {
        AnnotationSpot(href: href, page: page, progression: p, totalProgression: total)
    }

    private func split(_ current: Locator?) -> AnnotationReadingSplit {
        AnnotationReadingSplit(current: current, spineHrefs: spine)
    }

    @Test func earlierChapterIsReadLaterIsAhead() {
        let s = split(here())
        #expect(!s.isAhead(spot("ch1.xhtml", 0.9)))
        #expect(s.isAhead(spot("ch3.xhtml", 0.0)))
    }

    @Test func sameChapterOrdersByProgression() {
        let s = split(here())
        #expect(!s.isAhead(spot("ch2.xhtml", 0.2)))
        #expect(s.isAhead(spot("ch2.xhtml", 0.7)))
    }

    @Test func onTheCurrentPageCountsAsRead() {
        let s = split(here())
        #expect(!s.isAhead(spot("ch2.xhtml", 0.5)))
        #expect(s.isAhead(spot("ch2.xhtml", 0.51)))
    }

    @Test func noPositionMeansEverythingRead() {
        let s = split(nil)
        #expect(!s.hasPosition)
        #expect(!s.isAhead(spot("ch3.xhtml", 0.9, total: 0.99)))
        let empty = split(here(nil, nil, total: nil))
        #expect(!empty.hasPosition)
        #expect(!empty.isAhead(spot("ch3.xhtml", 0.9)))
    }

    @Test func startAndEndOfBook() {
        let start = split(here("ch1.xhtml", 0, total: 0))
        #expect(start.isAhead(spot("ch2.xhtml", 0.1)))
        #expect(!start.isAhead(spot("ch1.xhtml", 0)))
        let end = split(here("ch3.xhtml", 1, total: 1))
        #expect(!end.isAhead(spot("ch3.xhtml", 1)))
        #expect(!end.isAhead(spot("ch1.xhtml", 0.3)))
    }

    @Test func pdfComparesByPage() {
        let s = split(here(nil, nil, total: 0.4, page: 10))
        #expect(!s.isAhead(spot(nil, nil, page: 10)))
        #expect(!s.isAhead(spot(nil, nil, page: 3)))
        #expect(s.isAhead(spot(nil, nil, page: 11)))
    }

    @Test func fallsBackToBookProgressWhenChapterUnknown() {
        let s = AnnotationReadingSplit(current: here("zzz.xhtml", nil, total: 0.5), spineHrefs: spine)
        #expect(s.isAhead(spot("other.xhtml", nil, total: 0.8)))
        #expect(!s.isAhead(spot("other.xhtml", nil, total: 0.2)))
        #expect(!s.isAhead(spot("other.xhtml", nil, total: nil)))
    }

    @Test func splitKeepsOrderAcrossMixedTypes() {
        let s = split(here())
        let mine = makeHighlightRecord(locator: here("ch3.xhtml", 0.1, total: 0.9))
        let early = makeHighlightRecord(locator: here("ch1.xhtml", 0.1, total: 0.1))
        let member = TeamMember(id: "u", initial: "U", colorSlot: 1, username: "u")
        let a = TeammateAnnotation(id: "t", userId: "u", kind: .note, quote: "q", note: "n",
                                   href: "ch3.xhtml", progression: 0.2, totalProgression: 0.8,
                                   page: nil, textBefore: nil, textAfter: nil)
        let rows: [MergedListRow] = [.own(.highlight(mine)), .own(.highlight(early)),
                                     .teammate(TeammateAnnotationDisplay(annotation: a, member: member))]
        let result = s.split(rows, spot: AnnotationSpot.init)
        #expect(result.read == [.own(.highlight(early))])
        #expect(result.ahead.count == 2)
        #expect(result.ahead.first == .own(.highlight(mine)))
    }

    @Test func slackNeverCrossesAChapterBoundary() {
        let s = split(here("ch1.xhtml", 0.99, total: 0.33))
        #expect(s.isAhead(spot("ch2.xhtml", 0.0, total: 0.34)))
        #expect(s.isAhead(spot("ch2.xhtml", 0.001)))
        let seen = AnnotationReadingSplit(
            current: here("ch1.xhtml", 0.99, total: 0.33), visible: 0.99...1.0, spineHrefs: spine)
        #expect(!seen.isAhead(spot("ch1.xhtml", 1.0)))
    }

    @Test func visibleRangeDecidesTheCurrentPage() {
        // Long chapter (50+ screens): a page is ~0.01 of it. Page at 0.50 ends at 0.51.
        let s = AnnotationReadingSplit(
            current: here("ch2.xhtml", 0.50, total: 0.5), visible: 0.50...0.51, spineHrefs: spine)
        #expect(!s.isAhead(spot("ch2.xhtml", 0.505)))
        #expect(!s.isAhead(spot("ch2.xhtml", 0.5099)))
        // A highlight on the next page starts exactly where this page's range ends.
        #expect(s.isAhead(spot("ch2.xhtml", 0.51)))
        #expect(s.isAhead(spot("ch2.xhtml", 0.515)))
        #expect(s.isAhead(spot("ch2.xhtml", 0.52)))
        #expect(!s.isAhead(spot("ch2.xhtml", 0.50)))
        #expect(!s.isAhead(spot("ch2.xhtml", 0.40)))
    }

    @Test func terminalRangeIncludesTheChapterEnd() {
        let s = AnnotationReadingSplit(
            current: here("ch2.xhtml", 0.99, total: 0.6), visible: 0.99...1.0, spineHrefs: spine)
        #expect(!s.isAhead(spot("ch2.xhtml", 1.0)))
        #expect(s.isAhead(spot("ch3.xhtml", 0.0)))
    }

    @Test func shortChapterPageReachesFarther() {
        // Short chapter: one page spans most of it, so a later same-page row is read.
        let s = AnnotationReadingSplit(
            current: here("ch2.xhtml", 0.0, total: 0.4), visible: 0.0...0.8, spineHrefs: spine)
        #expect(!s.isAhead(spot("ch2.xhtml", 0.7)))
        #expect(s.isAhead(spot("ch2.xhtml", 0.9)))
        #expect(s.isAhead(spot("ch3.xhtml", 0.0)))
    }

    @Test func noVisibleRangeTreatsOnlyThePageStartAsRead() {
        let s = split(here("ch2.xhtml", 0.50, total: 0.5))
        #expect(!s.isAhead(spot("ch2.xhtml", 0.50)))
        #expect(!s.isAhead(spot("ch2.xhtml", 0.49)))
        #expect(s.isAhead(spot("ch2.xhtml", 0.515)))
    }

    @Test func visibleRangeNeverLeaksIntoTheNextChapter() {
        let s = AnnotationReadingSplit(
            current: here("ch1.xhtml", 0.99, total: 0.33), visible: 0.99...1.0, spineHrefs: spine)
        #expect(s.isAhead(spot("ch2.xhtml", 0.0)))
    }

    @Test func missingChapterProgressionUsesBookProgress() {
        let s = split(here("ch2.xhtml", 0.5, total: 0.5))
        #expect(s.isAhead(spot("ch2.xhtml", nil, total: 0.8)))
        #expect(!s.isAhead(spot("ch2.xhtml", nil, total: 0.3)))
        #expect(!s.isAhead(spot("ch2.xhtml", nil, total: nil)))
        // The current place has no chapter progression either.
        let noLocal = split(here("ch2.xhtml", nil, total: 0.5))
        #expect(noLocal.isAhead(spot("ch2.xhtml", 0.9, total: 0.8)))
        #expect(!noLocal.isAhead(spot("ch2.xhtml", 0.1, total: 0.4)))
    }

    @Test func teammateRowWithoutChapterProgressionUsesBookProgress() {
        let s = split(here("ch2.xhtml", 0.5, total: 0.5))
        let member = TeamMember(id: "u", initial: "U", colorSlot: 1, username: "u")
        let a = TeammateAnnotation(id: "t", userId: "u", kind: .note, quote: "q", note: "n",
                                   href: "ch2.xhtml", progression: nil, totalProgression: 0.8,
                                   page: nil, textBefore: nil, textAfter: nil)
        let row = MergedListRow.teammate(TeammateAnnotationDisplay(annotation: a, member: member))
        #expect(s.isAhead(AnnotationSpot(row)))
    }

    // The sheet renders only the `read` half until Show is tapped, so ahead notes,
    // bookmarks and teammate rows must all land in `ahead` (their text is never built).
    @Test func aheadNotesBookmarksAndTeammatesAreAllWithheld() {
        let s = split(here())
        let note = makeAnnotationRecord(locator: here("ch3.xhtml", 0.1, total: 0.9), content: "SPOILER note")
        let mark = makeBookmarkRecord(locator: here("ch3.xhtml", 0.2, total: 0.9), title: "SPOILER mark")
        let readNote = makeAnnotationRecord(locator: here("ch1.xhtml", 0.2, total: 0.1))
        let items: [AnnotationStreamItem] = [.standalone(note), .standalone(readNote)]
        let notes = s.split(items) { item -> AnnotationSpot in AnnotationSpot(MergedListRow.own(item)) }
        #expect(notes.ahead == [.standalone(note)])
        #expect(notes.read == [.standalone(readNote)])
        let marks = s.split([mark]) { AnnotationSpot($0.locator) }
        #expect(marks.read.isEmpty && marks.ahead.count == 1)
    }

    @Test func visibleRangeBroadcastIsFreshAndClearsWhenUnknown() {
        let center = NotificationCenter()
        var seen: [ClosedRange<Double>?] = []
        let token = center.addObserver(forName: .readerVisibleRangeDidChange, object: nil, queue: nil) {
            seen.append($0.visibleRange)
        }
        defer { center.removeObserver(token) }
        ReadiumPositionBroadcast.postVisibleRange(0.0...1.0, on: center)
        ReadiumPositionBroadcast.postVisibleRange(0.0...0.4, on: center)   // font enlarged
        ReadiumPositionBroadcast.postVisibleRange(nil, on: center)         // unknown: not stale
        #expect(seen.count == 3)
        #expect(seen[0] == 0.0...1.0 && seen[1] == 0.0...0.4 && seen[2] == nil)
    }

    @Test func positionBroadcastCarriesTheVisibleRange() {
        let center = NotificationCenter()
        var got: ClosedRange<Double>?
        var none = true
        let token = center.addObserver(forName: .readerPositionDidChange, object: nil, queue: nil) {
            got = $0.visibleRange
        }
        defer { center.removeObserver(token) }
        ReadiumPositionBroadcast.post(here(), on: center, visible: 0.5...0.51)
        #expect(got == 0.5...0.51)
        ReadiumPositionBroadcast.post(here(), on: center)
        none = got == nil
        #expect(none)
    }
}
