//
//  Shpindle (task 0178): not part of upstream Readium.
//
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

/// The order in which `PaginationView` loads its spreads.
///
/// The current spread comes first, then the following spreads until they hold
/// `nextPositionCount` positions, then the preceding ones until they hold
/// `previousPositionCount`. Each spread is loaded once, one at a time.
///
/// With `holdsNeighbours`, only the current spread is handed out until
/// `releaseNeighbours()`. The host releases the hold once the current page is
/// on screen, so the neighbours' web views don't compete with it during an
/// open. A turn that outruns the hold loads its target on demand.
///
/// Public only so the app's tests can check the order.
public struct SpreadLoadQueue<Location> {
    public struct Entry {
        public let index: Int
        public let location: Location
    }

    /// Spreads still to load, in load order.
    public private(set) var entries: [Entry] = []
    public private(set) var currentIndex = 0
    public private(set) var holdsNeighbours: Bool

    public init(holdsNeighbours: Bool = false) {
        self.holdsNeighbours = holdsNeighbours
    }

    /// Hands out the neighbours from now on. A hold is not taken again.
    public mutating func releaseNeighbours() {
        holdsNeighbours = false
    }

    public mutating func removeAll() {
        entries.removeAll()
    }

    /// Makes `index` the current spread and queues it at `location`, then its
    /// neighbours: following spreads at `following`, preceding ones at
    /// `preceding`. Queued spreads outside the new range are dropped.
    ///
    /// - Parameter positionCount: The positions in the spread at an index, or
    ///   nil to stop there.
    /// - Returns: The spreads to keep loaded.
    @discardableResult
    public mutating func setCurrent(
        _ index: Int,
        location: Location,
        pageCount: Int,
        nextPositionCount: Int,
        previousPositionCount: Int,
        following: Location,
        preceding: Location,
        positionCount: (Int) -> Int?
    ) -> ClosedRange<Int> {
        currentIndex = index
        var queued = [Entry(index: index, location: location)]

        func walk(by step: Int, upTo count: Int, at location: Location) -> Int {
            var last = index
            var remaining = count
            while remaining > 0 {
                let next = last + step
                guard 0 ..< pageCount ~= next else { break }
                queued.append(Entry(index: next, location: location))
                last = next
                guard let positions = positionCount(next) else { break }
                remaining -= positions
            }
            return last
        }

        let last = walk(by: 1, upTo: nextPositionCount, at: following)
        let first = walk(by: -1, upTo: previousPositionCount, at: preceding)
        entries = queued
        return first ... last
    }

    /// The next spread to load: the current one, then (unless held) the
    /// neighbours in order. Nil when there is nothing more to hand out now.
    public mutating func popNext() -> Entry? {
        if holdsNeighbours {
            guard let i = entries.firstIndex(where: { $0.index == currentIndex }) else { return nil }
            return entries.remove(at: i)
        }
        return entries.isEmpty ? nil : entries.removeFirst()
    }
}

extension SpreadLoadQueue.Entry: Equatable where Location: Equatable {}
extension SpreadLoadQueue.Entry: Sendable where Location: Sendable {}
extension SpreadLoadQueue: Sendable where Location: Sendable {}
