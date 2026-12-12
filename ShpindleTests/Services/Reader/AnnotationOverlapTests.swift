import Testing
import Foundation
@testable import Shpindle

@Suite("AnnotationOverlap (0164)")
struct AnnotationOverlapTests {
    private let own1 = UUID()
    private let own2 = UUID()

    private func cand(_ ref: AnnotationRef, _ quote: String, at: Double? = nil,
                      in loc: String? = "ch1.xhtml") -> OverlapCandidate {
        OverlapCandidate(ref: ref, location: loc, quote: quote, position: at)
    }

    @Test func loneAnnotationHasNoCompany() {
        let refs = AnnotationOverlap.refs(
            tapped: .own(own1), in: [cand(.own(own1), "the lighthouse keeper")])
        #expect(refs == [.own(own1)])
    }

    @Test func ownAndTeammateOnSameText() {
        let refs = AnnotationOverlap.refs(tapped: .own(own1), in: [
            cand(.teammate("t1"), "YES. YOU ARE HIM, TOO", at: 0.3),
            cand(.own(own1), "YES. YOU ARE HIM, TOO", at: 0.3)])
        #expect(refs == [.own(own1), .teammate("t1")])
    }

    @Test func fullCoverFromTheTeammateSide() {
        let refs = AnnotationOverlap.refs(tapped: .teammate("t1"), in: [
            cand(.own(own1), "ARE HIM", at: 0.3),
            cand(.teammate("t1"), "YES. YOU ARE HIM, TOO", at: 0.3)])
        #expect(refs == [.own(own1), .teammate("t1")])
    }

    @Test func twoTeammatesOverlapOrderedByPosition() {
        let refs = AnnotationOverlap.refs(tapped: .teammate("b"), in: [
            cand(.teammate("b"), "counts the tidemarks each evening", at: 0.5),
            cand(.teammate("a"), "tidemarks each evening and more", at: 0.4),
            cand(.teammate("c"), "something else entirely", at: 0.1)])
        #expect(refs == [.teammate("a"), .teammate("b")])
    }

    @Test func ownsComeFirstThenTeammates() {
        let refs = AnnotationOverlap.refs(tapped: .teammate("t"), in: [
            cand(.teammate("t"), "the same words here", at: 0.1),
            cand(.own(own2), "the same words here", at: 0.9),
            cand(.own(own1), "the same words here", at: 0.2)])
        #expect(refs == [.own(own1), .own(own2), .teammate("t")])
    }

    @Test func otherChapterDoesNotCount() {
        let refs = AnnotationOverlap.refs(tapped: .own(own1), in: [
            cand(.own(own1), "the same words here", in: "ch1.xhtml"),
            cand(.teammate("t"), "the same words here", in: "ch2.xhtml")])
        #expect(refs == [.own(own1)])
    }

    @Test func tinySharedTextIsNotAnOverlap() {
        let refs = AnnotationOverlap.refs(tapped: .own(own1), in: [
            cand(.own(own1), "the"), cand(.teammate("t"), "the lighthouse")])
        #expect(refs == [.own(own1)])
    }

    @Test func unknownTappedReturnsItself() {
        #expect(AnnotationOverlap.refs(tapped: .teammate("x"), in: []) == [.teammate("x")])
    }

    @Test func everyOverlappingAnnotationIsListed() {
        let many = (0..<80).map { cand(.teammate("t\($0)"), "identical quote text", at: Double($0) / 100) }
        let refs = AnnotationOverlap.refs(tapped: .teammate("t0"), in: many)
        #expect(refs.count == 80 && refs.contains(.teammate("t79")))
    }

    // MARK: Rendered hits (task 0166)

    @Test func hitListsOnlyWhatIsUnderTheTapNotSameQuoteElsewhere() {
        // Two copies of one sentence; the teammate shares only the other copy.
        let refs = AnnotationOverlap.refs(hit: [.own(own1)], tapped: .own(own1), in: [
            cand(.own(own1), "The keeper rings the bell at noon.", at: 0.2),
            cand(.own(own2), "The keeper rings the bell at noon.", at: 0.6),
            cand(.teammate("t"), "The keeper rings the bell at noon.", at: 0.6)])
        #expect(refs == [.own(own1)])
    }

    @Test func aShortRenderedOverlapCounts() {
        let refs = AnnotationOverlap.refs(hit: [.teammate("t"), .own(own1)], tapped: .own(own1), in: [
            cand(.own(own1), "low and the cat", at: 0.3), cand(.teammate("t"), "The tide was low", at: 0.3)])
        #expect(refs == [.own(own1), .teammate("t")])
    }

    @Test func hitAlwaysKeepsTheTappedOneAndDropsStrangers() {
        let refs = AnnotationOverlap.refs(hit: [.teammate("ghost"), .teammate("b"), .teammate("b")],
                                          tapped: .teammate("a"), in: [
            cand(.teammate("a"), "alpha", at: 0.2), cand(.teammate("b"), "beta", at: 0.1)])
        #expect(refs == [.teammate("b"), .teammate("a")])
        #expect(AnnotationOverlap.refs(hit: [], tapped: .teammate("x"), in: []) == [.teammate("x")])
    }

    @Test func decorationIdsMapBackToAnnotations() {
        #expect(ReadiumDecorationHighlightAdapter.annotationRef(forDecorationId: own1.uuidString) == .own(own1))
        #expect(ReadiumDecorationHighlightAdapter.annotationRef(forDecorationId: "team:abc:part2") == .teammate("abc"))
        #expect(ReadiumDecorationHighlightAdapter.annotationRef(forDecorationId: "team:abc:badge") == .teammate("abc"))
        #expect(ReadiumDecorationHighlightAdapter.annotationRef(forDecorationId: "search-1") == nil)
    }

    @Test func hitIdsCollapseToOneRefPerAnnotationBeforeTheBound() {
        // Review round 1: one teammate's many segments must not use up the bound.
        let segments = (0..<600).map { "team:wide:part\($0)" }
        let ids = segments + ["team:other", own1.uuidString, "team:wide"]
        let refs = ReadiumDecorationHighlightAdapter.annotationRefs(forDecorationIds: ids)
        #expect(refs == [.teammate("wide"), .teammate("other"), .own(own1)])
        let many = (0..<(ReadiumDecorationHighlightAdapter.maxHits + 200)).map { "team:t\($0)" }
        #expect(ReadiumDecorationHighlightAdapter.annotationRefs(forDecorationIds: many).count
                == ReadiumDecorationHighlightAdapter.maxHits)
    }

    @Test func everyTeammateTheWireKeepsPlusYoursFitsUnderTheBound() {
        // Review round 2: 1 of yours + every teammate annotation (500) = 501, all returned.
        let teammates = (0..<ShpindexTeamWire.maxAnnotations).map { "team:t\($0)" }
        let refs = ReadiumDecorationHighlightAdapter.annotationRefs(forDecorationIds: [own1.uuidString] + teammates)
        #expect(refs.count == ShpindexTeamWire.maxAnnotations + 1)
        #expect(refs.first == .own(own1) && refs.last == .teammate("t\(ShpindexTeamWire.maxAnnotations - 1)"))
    }
}
