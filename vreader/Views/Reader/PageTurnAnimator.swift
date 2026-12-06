// Purpose: The one page-turn style (task 0021): a very fast directional slide,
// or an equally fast cross-fade under Reduce Motion.
//
// Key decisions:
// - The new page is already rendered in place; `outgoing` is a snapshot of the
//   old page laid over it. Nothing waits for the animation to finish.
// - `finish()` jumps to the end state at once, so a new turn never queues
//   behind a running animation.
// - `finish()` also drops the snapshot: owners may keep a finished transition,
//   and it must not keep a full page image alive.
// - Interaction stays enabled while animating, so taps are never swallowed.
//
// @coordinates-with PageTurnDriver.swift, NativeTextPagedView.swift,
//   UnifiedPagedView.swift

#if canImport(UIKit)
import UIKit

enum PageTurnAnimator {
    enum Direction: Sendable, Equatable {
        case forward
        case backward

        var reversed: Direction { self == .forward ? .backward : .forward }
    }

    static let duration: TimeInterval = 0.13

    /// -1 when pages move left (forward in left-to-right books), +1 when right.
    static func slideSign(_ direction: Direction, rightToLeft: Bool) -> CGFloat {
        (direction == .forward) != rightToLeft ? -1 : 1
    }
}

/// One turn from the `outgoing` snapshot to the `incoming` views.
/// Progress 0 shows the old page, 1 the new one.
@MainActor
final class PageTurnTransition {
    let slideSign: CGFloat
    let width: CGFloat
    /// nil once finished.
    private var outgoing: UIView?
    private let incoming: [UIView]
    private let reduceMotion: Bool

    /// Adds `outgoing` on top of `container`'s content.
    init(
        outgoing: UIView, incoming: [UIView], in container: UIView,
        slideSign: CGFloat, reduceMotion: Bool
    ) {
        self.outgoing = outgoing
        self.incoming = incoming
        self.slideSign = slideSign
        self.width = container.bounds.width
        self.reduceMotion = reduceMotion
        outgoing.isUserInteractionEnabled = false
        container.addSubview(outgoing)
        hold()
    }

    /// Shows only the old page while the new one renders underneath. Not fully
    /// transparent: UIKit stops hit-testing below alpha 0.01.
    func hold() {
        guard let outgoing else { return }
        outgoing.transform = .identity
        outgoing.alpha = 1
        incoming.forEach {
            $0.transform = .identity
            $0.alpha = 0.02
        }
    }

    func setProgress(_ progress: CGFloat) {
        guard let outgoing else { return }
        if reduceMotion {
            outgoing.alpha = 1 - progress
            incoming.forEach { $0.alpha = progress }
        } else {
            let travelled = slideSign * width * progress
            outgoing.transform = CGAffineTransform(translationX: travelled, y: 0)
            incoming.forEach {
                $0.transform = CGAffineTransform(translationX: travelled - slideSign * width, y: 0)
                $0.alpha = 1
            }
        }
    }

    func animate(to progress: CGFloat, completion: @escaping @MainActor () -> Void) {
        UIView.animate(
            withDuration: PageTurnAnimator.duration, delay: 0,
            options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
        ) {
            self.setProgress(progress)
        } completion: { finished in
            // An interrupted animation was already finished by whoever cut it off.
            if finished { completion() }
        }
    }

    func finish() {
        outgoing?.layer.removeAllAnimations()
        outgoing?.removeFromSuperview()
        outgoing = nil
        incoming.forEach {
            $0.layer.removeAllAnimations()
            $0.transform = .identity
            $0.alpha = 1
        }
    }

    /// Turn for views that swap their content synchronously (TXT/MD paged).
    static func replaceContent(
        of view: UIView, in container: UIView, direction: PageTurnAnimator.Direction,
        apply: () -> Void
    ) -> PageTurnTransition {
        let snapshot = view.snapshotView(afterScreenUpdates: false) ?? UIView()
        snapshot.frame = view.frame
        apply()
        container.clipsToBounds = true
        let transition = PageTurnTransition(
            outgoing: snapshot, incoming: [view], in: container,
            slideSign: PageTurnAnimator.slideSign(direction, rightToLeft: false),
            reduceMotion: UIAccessibility.isReduceMotionEnabled
        )
        transition.setProgress(0)
        transition.animate(to: 1) { transition.finish() }
        return transition
    }
}
#endif
