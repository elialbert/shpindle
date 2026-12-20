//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import Foundation
import QuartzCore
import UIKit

/// Shpindle 0239: turns a paginated reflowable spread while a selection is
/// dragged, in place of WebKit's autoscroll (`SelectionAutoscrollGate`).
///
/// A selection drag is a finger down on the spread while it has a selection
/// and the scroll view is not being swiped. During one:
/// - the page is held on the page boundary it started on: any scroll that is
///   not one of this pager's turns is put back at once (a clamp, in case
///   WebKit scrolls by another path than the gated autoscroll);
/// - `SelectionDragPaging` says when the finger has dwelt in a margin zone,
///   and the pager turns one whole page with the same instant `scrollBy` as a
///   tap turn, then carries the selection to the finger on the new page, so
///   a finger that lifts right after a turn never leaves it on the page before. At the first or last page of the chapter nothing turns (a
///   selection cannot leave its chapter's web view).
///
/// It ends when the finger lifts, the selection goes, the reader swipes, or
/// the reader moves the page for another reason (then it stays off until the
/// finger lifts).
@MainActor
final class SelectionDragPager {
    typealias Sleep = @Sendable (TimeInterval) async throws -> Void

    private weak var hostView: UIView?
    private weak var scrollView: UIScrollView?
    /// Paginated, loaded and shown.
    private let isEnabled: @MainActor () -> Bool
    /// Moves the page by this many points (negative: to the left), then
    /// extends the selection to the finger (in the host view).
    private let turnPage: @MainActor (_ delta: CGFloat, _ finger: CGPoint) -> Void
    private let sleep: Sleep
    private let now: () -> TimeInterval

    private var paging: SelectionDragPaging
    private let recognizer = SelectionDragTouchRecognizer()
    /// The tracked finger, in the host view.
    private var finger: CGPoint?
    private var hasSelection = false
    /// The reader's page moved for another reason during this touch.
    private var isSuspendedUntilLift = false
    /// The page boundary held during a drag, and the page width it is for.
    private(set) var heldOffsetX: CGFloat?
    private var heldWidth: CGFloat = 0
    private var isClamping = false
    private var timer: Task<Void, Never>?
    private var timerDue: TimeInterval?

    init(
        hostView: UIView,
        scrollView: UIScrollView,
        settings: SelectionDragPaging.Settings = .init(),
        isEnabled: @escaping @MainActor () -> Bool,
        turnPage: @escaping @MainActor (_ delta: CGFloat, _ finger: CGPoint) -> Void,
        sleep: @escaping Sleep = { try await Task.sleep(nanoseconds: UInt64(max(0, $0) * 1_000_000_000)) },
        now: @escaping () -> TimeInterval = { CACurrentMediaTime() }
    ) {
        self.hostView = hostView
        self.scrollView = scrollView
        self.isEnabled = isEnabled
        self.turnPage = turnPage
        self.sleep = sleep
        self.now = now
        paging = SelectionDragPaging(settings: settings)

        recognizer.onBegan = { [weak self] touch in self?.touchBegan(touch) ?? false }
        recognizer.onMoved = { [weak self] point in self?.touchMoved(toWindowPoint: point) }
        recognizer.onEnded = { [weak self] in self?.touchEnded() }
    }

    /// Watches touches on `window`: the app's own window-level recognizers
    /// see the same stream, and a recognizer there is never in the way of the
    /// web view's or the pagination's own.
    func attach(to window: UIWindow?) {
        if recognizer.view === window { return }
        recognizer.view?.removeGestureRecognizer(recognizer)
        touchEnded()
        window?.addGestureRecognizer(recognizer)
    }

    /// The spread is going away.
    func detach() {
        recognizer.view?.removeGestureRecognizer(recognizer)
        touchEnded()
        hasSelection = false
    }

    func selectionDidChange(hasSelection: Bool) {
        self.hasSelection = hasSelection
        refresh()
    }

    /// The reader started swiping the page.
    func scrollViewWillBeginDragging() {
        refresh()
    }

    /// The page is moving for another reason than this pager (a tap turn, a
    /// jump, read aloud): stop holding it until the finger lifts.
    func pageWillMoveForReader() {
        guard finger != nil else { return }
        isSuspendedUntilLift = true
        refresh()
    }

    /// Puts back a scroll made during a drag that was not a turn.
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard paging.isActive, !isClamping, let held = heldOffsetX,
              abs(scrollView.contentOffset.x - held) > 0.5
        else { return }
        guard scrollView.bounds.width == heldWidth else {
            // A new page width (rotation, split view): the held offset is no
            // longer a page boundary; let the relayout place the page.
            pageWillMoveForReader()
            return
        }
        isClamping = true
        scrollView.contentOffset.x = held
        isClamping = false
    }

    // MARK: - Touches

    private func touchBegan(_ touch: UITouch) -> Bool {
        // Only touches on this spread's own views: its text and WebKit's
        // selection handles, not the chrome, the ink canvas or a neighbour.
        guard finger == nil, let hostView, hostView.window != nil, !hostView.isHidden,
              hostView.isUserInteractionEnabled, touch.view?.isDescendant(of: hostView) == true
        else { return false }
        let local = touch.location(in: hostView)
        guard hostView.bounds.contains(local) else { return false }
        finger = local
        isSuspendedUntilLift = false
        refresh()
        return true
    }

    private func touchMoved(toWindowPoint point: CGPoint) {
        guard let hostView, finger != nil else { return }
        let local = hostView.convert(point, from: nil)
        finger = local
        refresh()
        guard paging.isActive else { return }
        handle(paging.move(x: local.x, width: hostView.bounds.width, now: now()))
    }

    private func touchEnded() {
        finger = nil
        isSuspendedUntilLift = false
        refresh()
    }

    // MARK: - Drag state

    private var isSwiping: Bool {
        guard let pan = scrollView?.panGestureRecognizer else { return false }
        return pan.state == .began || pan.state == .changed
    }

    private func refresh() {
        let shouldDrag = finger != nil && hasSelection && !isSuspendedUntilLift && !isSwiping && isEnabled()
        if shouldDrag, !paging.isActive {
            start()
        } else if !shouldDrag, paging.isActive {
            stop()
        }
    }

    private func start() {
        guard let hostView, let scrollView, let finger, scrollView.bounds.width > 0 else { return }
        let held = Self.boundary(near: scrollView.contentOffset.x, in: scrollView)
        heldOffsetX = held
        heldWidth = scrollView.bounds.width
        if abs(scrollView.contentOffset.x - held) > 0.5 {
            // Never a half page: settle on the nearest boundary.
            isClamping = true
            scrollView.contentOffset.x = held
            isClamping = false
        }
        handle(paging.begin(x: finger.x, width: hostView.bounds.width, now: now()))
    }

    private func stop() {
        paging.end()
        heldOffsetX = nil
        cancelTimer()
    }

    /// The page boundary nearest `x`, inside the chapter.
    static func boundary(near x: CGFloat, in scrollView: UIScrollView) -> CGFloat {
        let width = scrollView.bounds.width
        guard width > 0 else { return x }
        let last = max(0, ((scrollView.contentSize.width / width).rounded() - 1) * width)
        return min(max(0, (x / width).rounded() * width), last)
    }

    // MARK: - Dwell and turns

    private func handle(_ action: SelectionDragPaging.Action) {
        switch action {
        case .none:
            cancelTimer()
        case let .wait(until: due):
            schedule(at: due)
        case let .turn(edge, next: due):
            turn(toward: edge)
            schedule(at: due)
        }
    }

    private func turn(toward edge: SelectionDragPaging.Edge) {
        guard let scrollView, let held = heldOffsetX, let finger else { return }
        let width = scrollView.bounds.width
        guard width > 0 else { return }
        let delta = edge == .left ? -width : width
        let target = held + delta
        // The first or last page of the chapter: nowhere to turn to.
        guard target >= 0, target < scrollView.contentSize.width - 0.5 else { return }
        heldOffsetX = target
        turnPage(delta, finger)
    }

    private func schedule(at due: TimeInterval) {
        if timer != nil, timerDue == due { return }
        cancelTimer()
        timerDue = due
        let sleep = self.sleep
        let delay = due - now()
        timer = Task { [weak self] in
            do {
                try await sleep(delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.timerFired()
        }
    }

    private func timerFired() {
        timer = nil
        timerDue = nil
        handle(paging.tick(now: now()))
    }

    private func cancelTimer() {
        timer?.cancel()
        timer = nil
        timerDue = nil
    }
}

/// Reports one finger's moves without ever claiming, delaying or cancelling a
/// touch (the app's `TouchActivityRecognizer` does the same for the menu).
final class SelectionDragTouchRecognizer: UIGestureRecognizer {
    /// Returns whether to follow this touch.
    var onBegan: ((UITouch) -> Bool)?
    var onMoved: ((CGPoint) -> Void)?
    var onEnded: (() -> Void)?
    private var tracked: UITouch?

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard tracked == nil, touches.count == 1, let touch = touches.first,
              onBegan?(touch) == true
        else { return }
        tracked = touch
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let tracked, touches.contains(tracked) else { return }
        onMoved?(tracked.location(in: nil))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(touches)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        finish(touches)
    }

    override func reset() {
        super.reset()
        if let tracked { finish([tracked]) }
    }

    private func finish(_ touches: Set<UITouch>) {
        guard let tracked, touches.contains(tracked) else { return }
        self.tracked = nil
        onEnded?()
    }
}
