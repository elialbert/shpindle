// Purpose: Drives animated page turns over a navigator whose own turns are
// instant (task 0021). Readium's built-in animation is fixed at 0.3s+ and drops
// turns requested while it runs, so we turn instantly underneath a snapshot of
// the old page and animate the pair ourselves.
//
// Key decisions:
// - Navigator turns run one at a time, in request order; none are dropped.
// - A new request finishes the running animation at once. A turn that is
//   already superseded when its page is ready is not animated at all.
// - A finger drag turns the page first, then follows the finger; abandoning
//   the drag slides back and turns the navigator back.
//
// @coordinates-with PageTurnAnimator.swift, ReadiumEPUBHost+Navigation.swift

#if canImport(UIKit)
import UIKit

@MainActor
final class PageTurnDriver {
    private final class Request {
        let direction: PageTurnAnimator.Direction
        let isDrag: Bool
        var translationX: CGFloat = 0
        /// nil while the finger is still down.
        var commit: Bool?
        var transition: PageTurnTransition?

        init(_ direction: PageTurnAnimator.Direction, isDrag: Bool) {
            self.direction = direction
            self.isDrag = isDrag
        }

        var progress: CGFloat {
            guard let transition, transition.width > 0 else { return 0 }
            return min(max(translationX * transition.slideSign / transition.width, 0), 1)
        }
    }

    private weak var host: UIView?
    private let turnPage: @MainActor (Bool) async -> Bool
    private let isRightToLeft: @MainActor () -> Bool
    private let reduceMotion: @MainActor () -> Bool
    private let awaitPaint: @MainActor () async -> Void

    private var tail: Task<Void, Never>?
    /// The most recently requested turn; older ones are superseded.
    private var latest: Request?
    /// The turn whose old-page snapshot is currently on screen.
    private var visible: Request?
    private var drag: Request?

    init(
        host: UIView,
        turnPage: @escaping @MainActor (_ forward: Bool) async -> Bool,
        isRightToLeft: @escaping @MainActor () -> Bool,
        reduceMotion: @escaping @MainActor () -> Bool = { UIAccessibility.isReduceMotionEnabled },
        // About two frames: lets WebKit put the new page on screen.
        awaitPaint: @escaping @MainActor () async -> Void = {
            try? await Task.sleep(for: .milliseconds(34))
        }
    ) {
        self.host = host
        self.turnPage = turnPage
        self.isRightToLeft = isRightToLeft
        self.reduceMotion = reduceMotion
        self.awaitPaint = awaitPaint
    }

    /// Whether a released drag should keep the turn.
    static func commitsDrag(distance: CGFloat, velocity: CGFloat, slideSign: CGFloat) -> Bool {
        let travelled = distance * slideSign
        let speed = velocity * slideSign
        guard speed > -350 else { return false }
        return travelled >= 36 || (travelled >= 12 && speed >= 350)
    }

    func turn(_ direction: PageTurnAnimator.Direction) {
        start(Request(direction, isDrag: false))
    }

    func beginDrag(_ direction: PageTurnAnimator.Direction) {
        let request = Request(direction, isDrag: true)
        start(request)
        drag = request
    }

    func updateDrag(translationX: CGFloat) {
        guard let drag, drag.commit == nil else { return }
        drag.translationX = translationX
        if visible === drag { drag.transition?.setProgress(drag.progress) }
    }

    func endDrag(commit: Bool) {
        guard let request = drag else { return }
        drag = nil
        request.commit = commit
        if visible === request { settle(request) }
    }

    /// Ends the on-screen animation now (before a new turn, jump or teardown).
    func finishCurrent() {
        // A drag interrupted with the finger still down counts as turned.
        if let drag, drag.commit == nil {
            drag.commit = true
            self.drag = nil
        }
        guard let request = visible, let transition = request.transition else { return }
        visible = nil
        if request.commit == false {
            transition.hold()
            enqueue { [weak self] in await self?.turnBack(request) }
        } else {
            transition.finish()
        }
    }

    func waitUntilIdle() async {
        while let task = tail {
            await task.value
            if task == tail { return }
        }
    }

    // MARK: - Private

    private func start(_ request: Request) {
        finishCurrent()
        latest = request
        enqueue { [weak self] in await self?.run(request) }
    }

    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = tail
        tail = Task {
            await previous?.value
            await work()
        }
    }

    private func run(_ request: Request) async {
        guard let transition = makeTransition(request.direction) else { return }
        request.transition = transition
        guard await turnPage(request.direction == .forward) else {
            transition.finish()
            return
        }
        await awaitPaint()
        guard latest === request else {
            if request.commit == false { await turnBack(request) } else { transition.finish() }
            return
        }
        visible = request
        transition.setProgress(request.isDrag ? request.progress : 0)
        if !request.isDrag || request.commit != nil { settle(request) }
    }

    private func settle(_ request: Request) {
        request.transition?.animate(to: request.commit == false ? 0 : 1) { [weak self] in
            guard self?.visible === request else { return }
            self?.finishCurrent()
        }
    }

    private func turnBack(_ request: Request) async {
        _ = await turnPage(request.direction.reversed == .forward)
        await awaitPaint()
        request.transition?.finish()
    }

    private func makeTransition(_ direction: PageTurnAnimator.Direction) -> PageTurnTransition? {
        guard let host else { return nil }
        let content = host.subviews
        let snapshot = host.snapshotView(afterScreenUpdates: false) ?? UIView()
        snapshot.frame = host.bounds
        host.clipsToBounds = true
        return PageTurnTransition(
            outgoing: snapshot, incoming: content, in: host,
            slideSign: PageTurnAnimator.slideSign(direction, rightToLeft: isRightToLeft()),
            reduceMotion: reduceMotion()
        )
    }
}
#endif
