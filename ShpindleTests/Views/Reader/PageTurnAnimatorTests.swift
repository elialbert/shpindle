// Purpose: Tests for the one page-turn style — a very fast directional slide,
// or a cross-fade under Reduce Motion (task 0021).
//
// @coordinates-with PageTurnAnimator.swift

import Testing
import UIKit
@testable import Shpindle

@Suite("PageTurnAnimator")
@MainActor
struct PageTurnAnimatorTests {

    private func makeViews() -> (host: UIView, page: UIView) {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        let page = UIView(frame: host.bounds)
        host.addSubview(page)
        return (host, page)
    }

    @Test func durationIsTwentyFivePercentUnderTheFormer110ms() {
        #expect(abs(PageTurnAnimator.duration - 0.1105 * 0.75) < 0.0005)
    }

    @Test(arguments: [
        (PageTurnAnimator.Direction.forward, false, CGFloat(-1)),
        (.backward, false, 1),
        (.forward, true, 1),
        (.backward, true, -1),
    ])
    func slideSignFollowsReadingDirection(
        direction: PageTurnAnimator.Direction, rtl: Bool, expected: CGFloat
    ) {
        #expect(PageTurnAnimator.slideSign(direction, rightToLeft: rtl) == expected)
    }

    @Test func slideMovesOldPageOutAndNewPageIn() {
        let (host, page) = makeViews()
        let old = UIView(frame: host.bounds)
        let transition = PageTurnTransition(
            outgoing: old, incoming: [page], in: host, slideSign: -1, reduceMotion: false)
        transition.setProgress(0.25)
        #expect(old.transform.tx == -100)
        #expect(page.transform.tx == 300)
        #expect(page.alpha == 1)
    }

    @Test func reduceMotionCrossFadesWithoutMoving() {
        let (host, page) = makeViews()
        let old = UIView(frame: host.bounds)
        let transition = PageTurnTransition(
            outgoing: old, incoming: [page], in: host, slideSign: -1, reduceMotion: true)
        transition.setProgress(0.25)
        #expect(old.transform == .identity)
        #expect(page.transform == .identity)
        #expect(abs(old.alpha - 0.75) < 0.001)
        #expect(abs(page.alpha - 0.25) < 0.001)
    }

    @Test func finishLeavesOnlyTheNewPage() {
        let (host, page) = makeViews()
        let old = UIView(frame: host.bounds)
        let transition = PageTurnTransition(
            outgoing: old, incoming: [page], in: host, slideSign: -1, reduceMotion: false)
        transition.animate(to: 1) {}
        transition.finish()
        #expect(old.superview == nil)
        #expect(page.transform == .identity)
        #expect(page.alpha == 1)
    }

    @Test func heldNewPageStaysHitTestable() {
        let (host, page) = makeViews()
        let old = UIView(frame: host.bounds)
        old.isUserInteractionEnabled = true
        _ = PageTurnTransition(
            outgoing: old, incoming: [page], in: host, slideSign: -1, reduceMotion: false)
        // Taps during a turn must still reach the page.
        #expect(host.hitTest(CGPoint(x: 10, y: 10), with: nil) === page)
    }
}
