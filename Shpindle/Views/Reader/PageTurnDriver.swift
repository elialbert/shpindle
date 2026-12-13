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
// - A locator jump voids every earlier turn and rollback, then takes its place
//   in the same queue: it waits for the navigator call already in flight, and
//   turns requested meanwhile wait for it.
// - A caller that wants to jump only if no turn was requested since it last
//   looked (`jump(unlessTurnedSince:)`) is declined before anything is voided.
// - A turn that moved the page and was kept reports to `haptic` once, after its
//   animation (task 0062). Abandoned, refused and voided turns do not.
//
// @coordinates-with PageTurnAnimator.swift, ReadiumEPUBHost+Navigation.swift

#if canImport(UIKit)
import UIKit

@MainActor
final class PageTurnDriver {
    private final class Request {
        let direction: PageTurnAnimator.Direction
        let isDrag: Bool
        let isSwipe: Bool
        /// Stale once a jump has moved the driver to a newer generation.
        let generation: Int
        var translationX: CGFloat = 0
        /// nil while the finger is still down.
        var commit: Bool?
        var transition: PageTurnTransition?
        var performance: ReaderPerformance?

        init(_ direction: PageTurnAnimator.Direction, isDrag: Bool, isSwipe: Bool, generation: Int) {
            self.direction = direction
            self.isDrag = isDrag
            self.isSwipe = isSwipe
            self.generation = generation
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
    private let haptic: PageTurnHaptic?

    private var tail: Task<Void, Never>?
    /// The most recently requested turn; older ones are superseded.
    private var latest: Request?
    /// The turn whose old-page snapshot is currently on screen.
    private var visible: Request?
    private var drag: Request?
    /// The newest snapshot laid over the page, whatever state its turn is in.
    private var overlay: PageTurnTransition?
    private var generation = 0
    private(set) var navigationPerformance: ReaderPerformance?
    /// Counts every turn and drag requested, so a caller can tell whether the
    /// reader asked for more turns since it looked (task 0187).
    private(set) var requestSerial = 0

    init(
        host: UIView,
        turnPage: @escaping @MainActor (_ forward: Bool) async -> Bool,
        isRightToLeft: @escaping @MainActor () -> Bool,
        reduceMotion: @escaping @MainActor () -> Bool = { UIAccessibility.isReduceMotionEnabled },
        // About two frames: lets WebKit put the new page on screen.
        awaitPaint: @escaping @MainActor () async -> Void = {
            try? await Task.sleep(for: .milliseconds(34))
        },
        haptic: PageTurnHaptic? = nil
    ) {
        self.host = host
        self.turnPage = turnPage
        self.isRightToLeft = isRightToLeft
        self.reduceMotion = reduceMotion
        self.awaitPaint = awaitPaint
        self.haptic = haptic
    }

    /// Whether a released drag should keep the turn.
    static func commitsDrag(distance: CGFloat, velocity: CGFloat, slideSign: CGFloat) -> Bool {
        let travelled = distance * slideSign
        let speed = velocity * slideSign
        guard speed > -350 else { return false }
        return travelled >= 36 || (travelled >= 12 && speed >= 350)
    }

    func turn(_ direction: PageTurnAnimator.Direction, swipe: Bool = false) {
        start(Request(direction, isDrag: false, isSwipe: swipe, generation: generation))
    }

    func beginDrag(_ direction: PageTurnAnimator.Direction) {
        let request = Request(direction, isDrag: true, isSwipe: true, generation: generation)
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
        // Task 0206: a swipe's total includes the finger's travel; this is when it let go.
        request.performance?.mark("release")
        if visible === request { settle(request) }
    }

    /// Ends the on-screen animation now (before a new turn).
    func finishCurrent() {
        // A drag interrupted with the finger still down counts as turned.
        if let drag, drag.commit == nil {
            drag.commit = true
            self.drag = nil
        }
        guard let request = visible, let transition = request.transition else { return }
        visible = nil
        if request.commit == false {
            request.performance?.finish(completed: false)
            transition.hold()
            enqueue { [weak self] in await self?.turnBack(request) }
        } else {
            transition.finish()
            request.performance?.finish()
            haptic?.turnCompleted()
        }
    }

    /// Voids every queued, running and rolling-back turn and clears the screen
    /// (before a jump or teardown). A navigator call already made still lands.
    func invalidate() {
        latest?.performance?.finish(completed: false)
        visible?.performance?.finish(completed: false)
        generation += 1
        latest = nil
        visible = nil
        drag = nil
        overlay?.finish()
        overlay = nil
    }

    /// Runs a locator jump once the navigator is free. `navigate` stays in the
    /// caller's task, so cancellation still reaches it.
    func jump<T>(_ navigate: @MainActor () async -> T) async -> T {
        invalidate()
        let previous = tail
        let (landed, land) = AsyncStream.makeStream(of: Never.self)
        tail = Task {
            await previous?.value
            for await _ in landed {}
        }
        defer { land.finish() }
        await previous?.value
        return await navigate()
    }

    /// A navigation that bypasses the driver (read aloud's page turn) counts
    /// like a requested turn for `jump(unlessTurnedSince:)`.
    func noteExternalNavigation() { requestSerial += 1 }

    /// `jump`, unless a turn was requested since `serial` (a `requestSerial`
    /// read earlier): the jump would void it. Checked before anything is
    /// invalidated; nil when declined.
    func jump<T>(unlessTurnedSince serial: Int, _ navigate: @MainActor () async -> T) async -> T? {
        guard serial == requestSerial else { return nil }
        return await jump(navigate)
    }

    func waitUntilIdle() async {
        while let task = tail {
            await task.value
            if task == tail { return }
        }
    }

    // MARK: - Private

    private func start(_ request: Request) {
        requestSerial += 1
        let forward = request.direction == .forward
        let operation: ReaderPerformance.Operation = request.isSwipe
            ? (forward ? .swipeForward : .swipeBackward)
            : (forward ? .tapForward : .tapBackward)
        let trace = ReaderPerformance(operation)
        trace.input(at: request.isDrag ? ReaderPerformance.touchDown : ReaderPerformance.touchUp)
        request.performance = trace
        PageTurnTrace.begin()
        haptic?.turnStarted()
        finishCurrent()
        latest = request
        enqueue { [weak self] in
            guard let self else {
                request.performance?.finish(completed: false)
                return
            }
            await run(request)
        }
    }

    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = tail
        tail = Task {
            await previous?.value
            await work()
        }
    }

    private func run(_ request: Request) async {
        let trace = request.performance
        trace?.mark("queueEnd")
        guard request.generation == generation,
              let transition = makeTransition(request.direction) else {
            trace?.finish(completed: false)
            return
        }
        trace?.mark("snapshot")
        request.transition = transition
        overlay = transition
        PageTurnTrace.mark(.snapshot)
        navigationPerformance = trace
        #if DEBUG
        ReaderPerformance.lastTurn = trace
        #endif
        let turned = await turnPage(request.direction == .forward)
        navigationPerformance = nil
        guard turned else {
            transition.finish()
            trace?.finish(completed: false)
            return
        }
        trace?.mark("inkReady")
        await awaitPaint()
        guard request.generation == generation else {
            trace?.finish(completed: false)
            return
        }
        guard latest === request else {
            trace?.finish(completed: false)
            if request.commit == false {
                await turnBack(request)
            } else {
                transition.finish()
                haptic?.turnCompleted()
            }
            return
        }
        visible = request
        PageTurnTrace.mark(.revealed)
        trace?.mark("reveal")
        transition.setProgress(request.isDrag ? request.progress : 0)
        if !request.isDrag || request.commit != nil { settle(request) }
    }

    private func settle(_ request: Request) {
        request.performance?.mark("animationStart")
        request.transition?.animate(to: request.commit == false ? 0 : 1) { [weak self] in
            guard self?.visible === request else { return }
            PageTurnTrace.mark(.settled)
            request.performance?.finish(completed: request.commit != false)
            self?.finishCurrent()
        }
    }

    private func turnBack(_ request: Request) async {
        guard request.generation == generation else { return }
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
