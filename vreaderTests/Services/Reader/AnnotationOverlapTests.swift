import Testing
import Foundation
@testable import vreader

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
}
