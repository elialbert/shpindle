//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import CoreGraphics
import Foundation

/// Shpindle 0239: when a selection drag turns the page.
///
/// WebKit's own selection autoscroll slid a paginated chapter as soon as the
/// finger came near the edge of the text (a long press on the first word of a
/// line was enough), and kept sliding whichever way the finger went. The
/// reflowable spread now switches that autoscroll off and asks this instead:
///
/// - Only the outer `zoneWidth` of the page, at the screen's left or right
///   edge, is a trigger zone. The text itself, first and last words included,
///   never turns the page.
/// - The finger has to stay in a zone for `dwell` before the page turns, by
///   one whole page. If it stays on, the next page turns `repeatDelay` later.
/// - Leaving the zone cancels the wait. The page stays where it is, on a page
///   boundary, until the finger dwells in a zone again.
///
/// Pure logic: the caller passes the finger's x in the page's width and the
/// time, and schedules a `tick` at the time a `.wait` names.
@_spi(ShpindleTesting) public struct SelectionDragPaging: Sendable {
    public enum Edge: Equatable, Sendable {
        case left, right
    }

    public struct Settings: Equatable, Sendable {
        /// Width of each trigger zone, from the screen edge (owner may flip).
        public var zoneWidth: CGFloat
        /// How long the finger stays in a zone before the first turn (owner may flip).
        public var dwell: TimeInterval
        /// How long it stays on after a turn before the next one.
        public var repeatDelay: TimeInterval

        public init(zoneWidth: CGFloat = 16, dwell: TimeInterval = 0.5, repeatDelay: TimeInterval = 0.7) {
            self.zoneWidth = zoneWidth
            self.dwell = dwell
            self.repeatDelay = repeatDelay
        }
    }

    public enum Action: Equatable, Sendable {
        /// Nothing pending.
        case none
        /// Call `tick` at this time.
        case wait(until: TimeInterval)
        /// Turn one page toward this edge now, then call `tick` at `next`.
        case turn(Edge, next: TimeInterval)
    }

    public let settings: Settings
    /// A selection drag is going on.
    public private(set) var isActive = false
    /// The zone the finger is in, and when the next turn is due.
    private var pending: (edge: Edge, due: TimeInterval)?

    public init(settings: Settings = Settings()) {
        self.settings = settings
    }

    /// The zone at `x` in a page `width` points wide, if any.
    public func edge(atX x: CGFloat, width: CGFloat) -> Edge? {
        // A page too narrow for two zones and some text has none.
        guard width > settings.zoneWidth * 4 else { return nil }
        if x <= settings.zoneWidth { return .left }
        if x >= width - settings.zoneWidth { return .right }
        return nil
    }

    /// A selection drag started with the finger at `x`. A finger already in a
    /// zone waits the whole dwell from now: the long press that made the
    /// selection does not count toward it.
    public mutating func begin(x: CGFloat, width: CGFloat, now: TimeInterval) -> Action {
        isActive = true
        pending = nil
        return move(x: x, width: width, now: now)
    }

    /// The finger moved to `x`.
    public mutating func move(x: CGFloat, width: CGFloat, now: TimeInterval) -> Action {
        guard isActive else { return .none }
        guard let edge = edge(atX: x, width: width) else {
            // Out of the zones: no turn is pending, the page stays.
            pending = nil
            return .none
        }
        if let pending, pending.edge == edge {
            return .wait(until: pending.due)
        }
        let due = now + settings.dwell
        pending = (edge, due)
        return .wait(until: due)
    }

    /// The time a `.wait` or `.turn` named has come (or a later one).
    public mutating func tick(now: TimeInterval) -> Action {
        guard isActive, let current = pending else { return .none }
        guard now >= current.due else { return .wait(until: current.due) }
        let next = now + settings.repeatDelay
        pending = (current.edge, next)
        return .turn(current.edge, next: next)
    }

    /// The drag ended (finger lifted, selection gone, or the page moved for
    /// another reason).
    public mutating func end() {
        isActive = false
        pending = nil
    }
}
