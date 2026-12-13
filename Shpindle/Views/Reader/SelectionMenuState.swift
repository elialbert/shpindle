// Purpose: Pure logic for the reader's selection menu (task 0044): when it is
// shown, and where it goes relative to the selection.
//
// Task 0090: SelectionMenuTiming times the wait for the menu.
//
// @coordinates-with: SelectionPopoverPresenter.swift, SelectionTouchObserver.swift

import CoreGraphics
import Foundation

/// The menu is out of the way while a finger is down (a selection handle drag)
/// and comes back the moment it lifts.
///
/// Task 0184: no quiet period after a lift (task 0090 waited 150 ms for the
/// EPUB's trailing selection message). A request that arrives while the menu
/// is up (that trailing message, a PDF re-posting its selection as it
/// scrolls) moves the menu in place, so there is nothing to wait for.
///
/// Task 0194: once the user closes the menu or uses an action, a late request
/// for THAT selection is ignored so it cannot bring the menu back, but only
/// for `resurrectionWindow` and only while the selection is the same text. A
/// different selection, one made after the window (VoiceOver, a hardware
/// keyboard, Switch Control: no touch involved), a selection that went away
/// (`selectionCleared()`), or the next touch all take requests again.
struct SelectionMenuState: Equatable, Sendable {
    /// Covers the EPUB bridge's 50 ms throttled trailing post plus latency.
    static let resurrectionWindow: Double = 0.5

    private(set) var isTouching = false
    private var dismissedSelection: DismissedSelection?

    private struct DismissedSelection: Equatable, Sendable {
        let text: String?
        let at: Double
    }

    var isMenuVisible: Bool { !isTouching }

    /// Whether a request for `text` at `time` (seconds, monotonic) may show the
    /// menu. Accepting one ends the dismissal, so a menu that is up never
    /// drops a later update of the selection (shrinking back to the closed text).
    mutating func acceptsRequest(for text: String, at time: Double) -> Bool {
        if let dismissed = dismissedSelection,
           time - dismissed.at < Self.resurrectionWindow,
           // Without a known text, any request inside the window is a late one.
           dismissed.text == nil || dismissed.text == text {
            return false
        }
        dismissedSelection = nil
        return true
    }

    mutating func touchBegan() {
        isTouching = true
        dismissedSelection = nil
    }

    mutating func touchEnded() {
        isTouching = false
    }

    /// The user closed the menu or used one of its actions; `text` is the
    /// selection it was for.
    mutating func dismissed(selection text: String?, at time: Double) {
        dismissedSelection = DismissedSelection(text: text, at: time)
    }

    /// The reader's selection went away: the next one is a new selection.
    mutating func selectionCleared() {
        dismissedSelection = nil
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
