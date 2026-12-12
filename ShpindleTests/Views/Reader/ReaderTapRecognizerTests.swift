import CoreGraphics
import ReadiumNavigator
import Testing
@testable import Shpindle

@Suite("Reader tap recognition")
struct ReaderTapRecognizerTests {
    private let point = CGPoint(x: 100, y: 200)

    @Test func downThenUpIsATap() {
        var recognizer = ReaderTapRecognizer()
        let tap1 = recognizer.receive(.down, id: 1, at: point)
        #expect(!tap1)
        let tap2 = recognizer.receive(.up, id: 1, at: point)
        #expect(tap2)
    }

    /// Task 0049: Readium drops the `up` when the finger lifts over a highlight.
    @Test(arguments: [false, true])
    func tapsStillRecognizedAfterAPointerThatNeverEnded(moved: Bool) {
        var recognizer = ReaderTapRecognizer()
        _ = recognizer.receive(.down, id: 1, at: point)
        if moved { _ = recognizer.receive(.move, id: 1, at: CGPoint(x: 140, y: 200)) }
        for id in 2...3 {
            _ = recognizer.receive(.down, id: id, at: point)
            let tap3 = recognizer.receive(.up, id: id, at: point)
            #expect(tap3)
        }
    }

    @Test func largeDragIsNotATap() {
        var recognizer = ReaderTapRecognizer()
        _ = recognizer.receive(.down, id: 1, at: point)
        _ = recognizer.receive(.move, id: 1, at: CGPoint(x: 140, y: 200))
        let tap4 = recognizer.receive(.up, id: 1, at: point)
        #expect(!tap4)
    }

    @Test func slowTapDriftingInSmallMovesIsStillATap() {
        var recognizer = ReaderTapRecognizer()
        _ = recognizer.receive(.down, id: 1, at: point)
        for step in 1...4 {
            let drifted = CGPoint(x: 100 + CGFloat(step) * 1.5, y: 200 + CGFloat(step))
            _ = recognizer.receive(.move, id: 1, at: drifted)
        }
        let tap5 = recognizer.receive(.up, id: 1, at: CGPoint(x: 106, y: 204))
        #expect(tap5)
    }

    /// The limit is on total travel, not on each step.
    @Test func slowDragInSmallMovesIsNotATap() {
        var recognizer = ReaderTapRecognizer()
        _ = recognizer.receive(.down, id: 1, at: point)
        for step in 1...8 {
            _ = recognizer.receive(.move, id: 1, at: CGPoint(x: 100 + CGFloat(step) * 2, y: 200))
        }
        let tap10 = recognizer.receive(.up, id: 1, at: CGPoint(x: 116, y: 200))
        #expect(!tap10)
    }

    @Test func cancelledTouchIsNotATap() {
        var recognizer = ReaderTapRecognizer()
        _ = recognizer.receive(.down, id: 1, at: point)
        _ = recognizer.receive(.cancel, id: 1, at: point)
        let tap6 = recognizer.receive(.up, id: 1, at: point)
        #expect(!tap6)
    }

    @Test func secondFingerMovingCancelsTheTap() {
        var recognizer = ReaderTapRecognizer()
        _ = recognizer.receive(.down, id: 1, at: point)
        _ = recognizer.receive(.down, id: 2, at: CGPoint(x: 200, y: 200))
        _ = recognizer.receive(.move, id: 1, at: CGPoint(x: 80, y: 200))
        let tap7 = recognizer.receive(.up, id: 2, at: CGPoint(x: 200, y: 200))
        #expect(!tap7)
        let tap8 = recognizer.receive(.up, id: 1, at: point)
        #expect(!tap8)
    }

    /// The `down` was over a highlight and dropped; its `up` arrives alone.
    @Test func upWithoutDownIsIgnored() {
        var recognizer = ReaderTapRecognizer()
        let tap9 = recognizer.receive(.up, id: 1, at: point)
        #expect(!tap9)
    }

    /// Task 0060: the link delegate runs on either side of the touch reaching us.
    @Test func aLinkClaimsTheTapAroundItsActivation() {
        let down = ContinuousClock.now
        var links = ReaderLinkTapGuard()
        #expect(!links.claims(tapBegunAt: down))
        for offset in [-100, 0, 100] {
            links.linkActivated(at: down + .milliseconds(offset))
            #expect(links.claims(tapBegunAt: down))
        }
    }

    @Test func anEarlierLinkDoesNotClaimALaterTap() {
        let down = ContinuousClock.now
        var links = ReaderLinkTapGuard()
        links.linkActivated(at: down - ReaderLinkTapGuard.lead - .milliseconds(1))
        #expect(!links.claims(tapBegunAt: down))
    }

    /// Rects are kept in scroll-content coordinates: a page turn within the
    /// chapter must not move them.
    @Test func cachedLinkRectsAreJudgedInContentCoordinates() throws {
        let page = NSObject()
        let size = CGSize(width: 400, height: 700)
        let content = CGSize(width: 2000, height: 700)
        // Scrolled one page along, with a link at viewport x 100...200, y 300...320.
        let links = try #require(ReaderLinkRects(
            scriptResult: [400.0, 0.0, 100.0, 300.0, 200.0, 320.0], page: page,
            size: size, contentSize: content, offset: CGPoint(x: 400, y: 0)))
        #expect(links.isNearLink(CGPoint(x: 550, y: 310)))
        #expect(links.isNearLink(CGPoint(x: 600 + ReaderLinkTapGuard.reach - 1, y: 310)))
        #expect(!links.isNearLink(CGPoint(x: 600 + ReaderLinkTapGuard.reach + 1, y: 310)))
        #expect(!links.isNearLink(CGPoint(x: 150, y: 310)))
    }

    @Test func cachedLinkRectsGoStaleWithTheLayout() throws {
        let page = NSObject()
        let size = CGSize(width: 400, height: 700)
        let content = CGSize(width: 2000, height: 700)
        let links = try #require(ReaderLinkRects(
            scriptResult: [0.0, 0.0], page: page, size: size, contentSize: content, offset: .zero))
        #expect(links.describes(page, size: size, contentSize: content))
        #expect(!links.describes(NSObject(), size: size, contentSize: content))
        #expect(!links.describes(page, size: CGSize(width: 700, height: 400), contentSize: content))
        #expect(!links.describes(page, size: size, contentSize: CGSize(width: 2400, height: 700)))
    }

    @Test(arguments: [
        [], [0.0], [0.0, 0.0, 1.0], [-400.0, 0.0],
    ] as [[Double]])
    func unusableLinkMeasurementsAreNotCached(values: [Double]) {
        #expect(ReaderLinkRects(
            scriptResult: values, page: NSObject(), size: .zero, contentSize: .zero, offset: .zero) == nil)
    }
}
