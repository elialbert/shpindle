// Purpose: Pure logic for the reader's selection menu (task 0044): when it is
// shown, and where it goes relative to the selection.
//
// Task 0090: SelectionMenuTiming times the wait for the menu.
//
// @coordinates-with: SelectionPopoverPresenter.swift, SelectionTouchObserver.swift

import CoreGraphics
import Foundation

/// The menu is out of the way while a finger is down (a selection handle drag)
/// or the selection is still changing, and comes back once both are over.
struct SelectionMenuState: Equatable, Sendable {
    /// Quiet time after a finger lift before the menu returns (task 0090: was
    /// 300 ms for every event, most of the wait people noticed). It covers
    /// the trailing selection message an EPUB sends after the lift (Readium's
    /// 50 ms JS debounce plus the bridge, ~110 ms in the simulator), so the
    /// menu does not show and then hide again for it.
    static let liftDelay: Duration = .milliseconds(150)
    /// Quiet time after a selection change. Short, since with no finger down
    /// the change is usually the final one, but long enough that a burst (a
    /// PDF scroll re-posting the selection every frame) shows the menu once.
    static let changeDelay: Duration = .milliseconds(80)

    private(set) var isTouching = false
    private(set) var isSettled = false
    /// Bumped by every event that restarts the quiet period.
    private(set) var revision = 0
    /// How long the quiet period started at `revision` lasts.
    private(set) var settleDelay: Duration = changeDelay

    var isMenuVisible: Bool { !isTouching && isSettled }

    mutating func selectionChanged() {
        isSettled = false
        revision += 1
        settleDelay = Self.changeDelay
    }

    mutating func touchBegan() {
        isTouching = true
        isSettled = false
    }

    mutating func touchEnded() {
        isTouching = false
        isSettled = false
        revision += 1
        settleDelay = Self.liftDelay
    }

    /// The quiet period started at `revision` ran out. Stale timers do nothing.
    mutating func settle(revision: Int) {
        guard revision == self.revision else { return }
        isSettled = true
    }
}

/// Places the menu card clear of the selection and its drag handles.
/// All rects share one coordinate space.
enum SelectionMenuPlacement {
    /// Room left for a selection handle's knob and its touch target.
    static let handleClearance: CGFloat = 28
    static let edgeMargin: CGFloat = 8
    static let sideInset: CGFloat = 18
    static let maxWidth: CGFloat = 420
    /// Bottom gap when the selection's position is unknown.
    static let fallbackBottomInset: CGFloat = 100

    static func cardWidth(containerWidth: CGFloat) -> CGFloat {
        max(0, min(containerWidth - sideInset * 2, maxWidth))
    }

    /// The area the card may use: the container within the safe area, above
    /// any bar drawn over its bottom.
    static func visibleBounds(
        container: CGRect, safe: CGRect, bottomObstructionTop: CGFloat?
    ) -> CGRect {
        let inSafeArea = container.intersection(safe)
        var bounds = inSafeArea.isNull ? container : inSafeArea
        if let top = bottomObstructionTop, top > bounds.minY, top < bounds.maxY {
            bounds.size.height = top - bounds.minY
        }
        return bounds
    }

    /// Above the selection if it fits, else below it. When the selection leaves
    /// room on neither side, the card hugs the edge of the roomier side.
    static func frame(selection: CGRect?, cardSize: CGSize, bounds: CGRect) -> CGRect {
        let minX = bounds.minX + edgeMargin
        let maxX = max(minX, bounds.maxX - edgeMargin - cardSize.width)
        let minY = bounds.minY + edgeMargin
        let maxY = max(minY, bounds.maxY - edgeMargin - cardSize.height)

        let centerX = selection?.midX ?? bounds.midX
        let x = min(max(centerX - cardSize.width / 2, minX), maxX)

        let y: CGFloat
        if let selection {
            let above = selection.minY - handleClearance - cardSize.height
            let below = selection.maxY + handleClearance
            if above >= minY, above <= maxY {
                y = above
            } else if below <= maxY, below >= minY {
                y = below
            } else {
                y = selection.minY - bounds.minY >= bounds.maxY - selection.maxY ? minY : maxY
            }
        } else {
            y = min(max(bounds.maxY - fallbackBottomInset - cardSize.height, minY), maxY)
        }
        return CGRect(origin: CGPoint(x: x, y: y), size: cardSize)
    }
}

/// Timestamps (seconds, one monotonic clock) of one selection's way to its
/// menu. Pure, so the arithmetic is unit-testable; the presenter feeds it.
struct SelectionMenuTiming: Equatable, Sendable {
    /// When the latest touch went down.
    let touchDownAt: Double?
    /// The first menu request for this selection.
    let requestAt: Double
    /// When the latest finger lift happened.
    private(set) var touchUpAt: Double?
    private(set) var requests = 1

    init(requestAt: Double, touchDownAt: Double? = nil, touchUpAt: Double? = nil) {
        self.requestAt = requestAt
        self.touchDownAt = touchDownAt
        self.touchUpAt = touchUpAt
    }

    mutating func requested() { requests += 1 }

    mutating func touchEnded(at time: Double) { touchUpAt = time }

    /// Milliseconds for the performance log once the menu is shown at `shownAt`.
    func metrics(shownAt: Double) -> [String: Double] {
        var result: [String: Double] = ["requestToShown": (shownAt - requestAt) * 1000]
        if let touchDownAt, touchDownAt <= requestAt {
            result["touchDownToRequest"] = (requestAt - touchDownAt) * 1000
        }
        if let touchUpAt, touchUpAt <= shownAt {
            result["touchUpToShown"] = (shownAt - touchUpAt) * 1000
            if touchUpAt <= requestAt {
                result["touchUpToRequest"] = (requestAt - touchUpAt) * 1000
            }
        }
        result["requests"] = Double(requests)
        return result
    }
}
