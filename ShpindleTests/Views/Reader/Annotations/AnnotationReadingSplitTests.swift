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
        #expect(!s.isAhead(spot("ch2.xhtml", 0.51)))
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
}
