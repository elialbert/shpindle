//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import ReadiumShared
import UIKit

// Shpindle 0178: `PageLocation`, `PageView`, `PaginationViewDelegate` and
// `PaginationView` are SPI-public so the app's tests can drive the pagination
// with stand-in pages (`@_spi(ShpindleTesting) import ReadiumNavigator`).
@_spi(ShpindleTesting) public enum PageLocation: Equatable {
    case start
    case end
    case locator(Locator)

    init(_ locator: Locator?) {
        self = locator.map { .locator($0) }
            ?? .start
    }

    var isStart: Bool {
        switch self {
        case .start:
            return true
        case let .locator(locator) where locator.locations.progression ?? 0 == 0:
            return true
        default:
            return false
        }
    }
}

@_spi(ShpindleTesting) public protocol PageView {
    /// Moves the page to the given internal location.
    func go(to location: PageLocation, animated: Bool) async

    /// Shpindle 0178: returns once the page is visible (it may move to its
    /// location before it is shown).
    func waitUntilShown() async

    /// Whether the page has live content that can report a drawn frame
    /// (`nextFrame()`). False while it is still loading.
    var canSignalFrame: Bool { get }

    /// Returns `true` once the page has drawn a frame after this call, or
    /// `false` if it could not tell. Shpindle (task 0179).
    func nextFrame() async -> Bool
}

@_spi(ShpindleTesting) public extension PageView {
    func waitUntilShown() async {}
}

@_spi(ShpindleTesting) public protocol PaginationViewDelegate: AnyObject {
    /// Creates the page view for the page at given index.
    func paginationView(_ paginationView: PaginationView, pageViewAtIndex index: Int) -> (UIView & PageView)?

    /// Called when the page views were updated.
    func paginationViewDidUpdateViews(_ paginationView: PaginationView)

    /// Returns the number of positions (as in `Publication.positionList`) in the page view at given index.
    func paginationView(_ paginationView: PaginationView, positionCountAtIndex index: Int) -> Int
}

@_spi(ShpindleTesting) public final class PaginationView: UIView, Loggable {
    public weak var delegate: PaginationViewDelegate?

    /// Total number of page views to be paginated.
    public private(set) var pageCount: Int = 0

    /// Index of the page currently being displayed.
    public private(set) var currentIndex: Int = 0

    /// Direction for the reading progression.
    private(set) var readingProgression: ReadingProgression = .ltr

    /// Pre-loaded page views, indexed by their position.
    public private(set) var loadedViews: [Int: UIView & PageView] = [:]

    /// Shpindle 0178: page views whose `go(to:)` has completed and that are
    /// shown, so a turn to one shows a laid-out page.
    private var readyIndices: Set<Int> = []

    /// Shpindle 0178: bumped when the loaded views are thrown away (reload,
    /// removal), so a load awaited across it does not touch the new state.
    private var generation = 0

    /// Number of positions (as in `Publication.positionList`) to preload before and after the
    /// current page.
    private let preloadPreviousPositionCount: Int
    private let preloadNextPositionCount: Int

    /// Shpindle 0178: the pages to load next, current first, neighbours held
    /// until `releaseNeighbourPreload()` when the host asked for a hold.
    private var loadQueue: SpreadLoadQueue<PageLocation>

    /// Shpindle 0178: load loops running. As upstream, a replaced loop keeps
    /// popping the queue, so the open loads its current and next spread at
    /// once (measured faster on the simulator than one at a time).
    private var runningLoads = 0

    /// Shpindle 0178: spreads a loop is loading, and where to, so another loop
    /// does not load the same spread to the same place at the same time.
    private var inFlight: [Int: PageLocation] = [:]

    /// Returns whether the page views are loaded.
    var isEmpty: Bool {
        loadedViews.isEmpty
    }

    /// Return the currently presented page view from the Views array.
    var currentView: (UIView & PageView)? {
        loadedViews[currentIndex]
    }

    /// Loaded page views in reading order.
    private var orderedViews: [UIView & PageView] {
        var orderedViews = loadedViews
            .sorted { $0.key < $1.key }
            .map(\.value)

        if readingProgression == .rtl {
            orderedViews.reverse()
        }

        return orderedViews
    }

    private let scrollView = UIScrollView()

    /// Set while a transition animation is in progress to prevent
    /// `layoutSubviews` from resetting `contentOffset` and interrupting the
    /// animation.
    private var isAnimatingContentOffset = false

    /// Allows the scroll view to scroll.
    public var isScrollEnabled: Bool {
        didSet { scrollView.isScrollEnabled = isScrollEnabled }
    }

    /// - Parameter holdsNeighbourPreload: Shpindle 0178: load only the current
    ///   page until `releaseNeighbourPreload()`.
    public init(
        frame: CGRect,
        preloadPreviousPositionCount: Int,
        preloadNextPositionCount: Int,
        isScrollEnabled: Bool,
        holdsNeighbourPreload: Bool = false
    ) {
        self.preloadPreviousPositionCount = preloadPreviousPositionCount
        self.preloadNextPositionCount = preloadNextPositionCount
        self.isScrollEnabled = isScrollEnabled
        loadQueue = SpreadLoadQueue(holdsNeighbours: holdsNeighbourPreload)

        super.init(frame: frame)

        scrollView.delegate = self
        scrollView.frame = bounds
        scrollView.autoresizingMask = [.flexibleHeight, .flexibleWidth]
        scrollView.isPagingEnabled = true
        scrollView.bounces = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.isScrollEnabled = isScrollEnabled
        addSubview(scrollView)

        // Adds an empty view before the scroll view to have a consistent behavior on all iOS
        // versions, regarding to the content inset adjustements. Even if
        // `automaticallyAdjustsScrollViewInsets` is not set to false on the navigator's parent
        // view controller, the scroll view insets won't be adjusted if the scroll view is not the
        // first child in the subviews hierarchy.
        insertSubview(UIView(frame: .zero), at: 0)
        // Prevents the content from jumping down when the status bar is toggled
        scrollView.contentInsetAdjustmentBehavior = .never
    }

    @available(*, unavailable)
    public required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override public func layoutSubviews() {
        guard !loadedViews.isEmpty else {
            scrollView.contentSize = bounds.size
            return
        }

        let size = scrollView.bounds.size
        scrollView.contentSize = CGSize(width: size.width * CGFloat(pageCount), height: size.height)

        for (index, view) in loadedViews {
            view.frame = CGRect(origin: CGPoint(x: xOffsetForIndex(index), y: 0), size: size)
        }

        if !isAnimatingContentOffset {
            scrollView.contentOffset.x = xOffsetForIndex(currentIndex)
        }
    }

    override public func willMove(toSuperview newSuperview: UIView?) {
        super.willMove(toSuperview: newSuperview)

        if newSuperview == nil {
            // Remove all spread views to break retain cycles
            for (_, view) in loadedViews {
                view.removeFromSuperview()
            }
            loadedViews.removeAll()
            readyIndices.removeAll()
            inFlight.removeAll()
            generation += 1
        }
    }

    override public func didMoveToWindow() {
        super.didMoveToWindow()

        if window == nil {
            loadPagesTask.cancel()
        } else {
            loadPages()
        }
    }

    /// Returns the x offset to the page view with given index in the scroll view.
    private func xOffsetForIndex(_ index: Int) -> CGFloat {
        (readingProgression == .rtl)
            ? scrollView.contentSize.width - (CGFloat(index + 1) * scrollView.bounds.width)
            : scrollView.bounds.width * CGFloat(index)
    }

    /// Reloads the pagination with the given total number of pages and current index.
    ///
    /// - Parameters:
    ///   - index: Index of the page to be displayed after reloading the pagination.
    ///   - location: Location to be displayed in the page.
    ///   - pageCount: Total number of pages in the pagination view.
    ///   - readingProgression: Direction of reading progression.
    public func reloadAtIndex(_ index: Int, location: PageLocation, pageCount: Int, readingProgression: ReadingProgression) {
        precondition(pageCount >= 1)
        precondition(0 ..< pageCount ~= index)

        self.pageCount = pageCount
        self.readingProgression = readingProgression

        for (_, view) in loadedViews {
            view.removeFromSuperview()
        }
        loadedViews.removeAll()
        readyIndices.removeAll()
        inFlight.removeAll()
        generation += 1
        loadQueue.removeAll()

        setCurrentIndex(index, location: location)
        #if DEBUG
        isInitialLoad = true
        #endif
    }

    /// Updates the current and pre-loaded views.
    private func setCurrentIndex(_ index: Int, location: PageLocation? = nil) {
        guard isEmpty || index != currentIndex else {
            return
        }

        // If no explicit location is given, we'll load either the beginning or the end of the
        // resource depending on the last index. This allows to navigate backward across resources,
        // starting from the end of each previous resource.
        let movingBackward = (currentIndex - 1 == index)
        let location = location ?? (movingBackward ? .end : .start)

        currentIndex = index
        #if DEBUG
        isInitialLoad = false
        #endif

        // To make sure that the views the most likely to be visible are loaded first, we first load
        // the current one, then the next ones and to finish the previous ones (`SpreadLoadQueue`).
        let keptIndices = loadQueue.setCurrent(
            index,
            location: location,
            pageCount: pageCount,
            nextPositionCount: preloadNextPositionCount,
            previousPositionCount: preloadPreviousPositionCount,
            following: .start,
            preceding: .end,
            positionCount: { [weak self] in
                guard let self else { return nil }
                return self.delegate?.paginationView(self, positionCountAtIndex: $0)
            }
        )

        for (i, view) in loadedViews {
            // Flushes the views that are not needed anymore.
            guard keptIndices ~= i else {
                view.removeFromSuperview()
                loadedViews.removeValue(forKey: i)
                readyIndices.remove(i)
                continue
            }
        }

        loadPages()
    }

    /// Shpindle 0178: the current page is on screen; load the neighbours held
    /// back by `holdsNeighbourPreload`. Does nothing without a hold, or after
    /// the first call.
    public func releaseNeighbourPreload() {
        guard loadQueue.holdsNeighbours else {
            return
        }
        loadQueue.releaseNeighbours()
        // A loop awaiting the current page carries on with the neighbours.
        if runningLoads == 0, window != nil {
            loadPages()
        }
    }

    private func loadPages() {
        loadPagesTask.replace { @MainActor in
            await loadQueuedPages()
            delegate?.paginationViewDidUpdateViews(self)
        }
    }

    private var loadPagesTask: Task<Void, Never>?

    /// Loads the queued pages in order. Several loops may run (see `runningLoads`).
    private func loadQueuedPages() async {
        runningLoads += 1
        defer { runningLoads -= 1 }

        while let entry = loadQueue.popNext() {
            guard inFlight[entry.index] != entry.location, let view = addView(at: entry.index) else {
                continue
            }
            let generation = generation
            inFlight[entry.index] = entry.location
            await view.go(to: entry.location, animated: false)
            if generation == self.generation, inFlight[entry.index] == entry.location {
                inFlight[entry.index] = nil
            }
            if entry.index == currentIndex {
                // The current page reports its location once moved: the host's
                // restore overlaps the spread's settle before it shows.
                markReadyWhenShown(view, at: entry.index)
                continue
            }
            await view.waitUntilShown()
            guard generation == self.generation, loadedViews[entry.index] === view else {
                continue
            }
            readyIndices.insert(entry.index)
            #if DEBUG
            if entry.index != currentIndex {
                Self.postNeighbourLoaded(offset: entry.index - currentIndex, initial: isInitialLoad)
            }
            #endif
        }
    }

    /// Counts `view` as ready for turns once it is shown, unless it was
    /// replaced or the pagination reloaded meanwhile.
    private func markReadyWhenShown(_ view: UIView & PageView, at index: Int) {
        let generation = generation
        Task { @MainActor [weak self, weak view] in
            await view?.waitUntilShown()
            guard let self, let view, generation == self.generation, self.loadedViews[index] === view else {
                return
            }
            self.readyIndices.insert(index)
        }
    }

    /// The page view at `index`, created if it is not loaded yet.
    private func addView(at index: Int) -> (UIView & PageView)? {
        if let view = loadedViews[index] {
            return view
        }
        guard let view = delegate?.paginationView(self, pageViewAtIndex: index) else {
            return nil
        }
        loadedViews[index] = view
        scrollView.addSubview(view)
        setNeedsLayout()
        return view
    }

    /// Shpindle 0178: a turn that outruns the preload waits for its page here
    /// rather than sliding to a page that has not been laid out (blank).
    ///
    /// - Returns: false when the pagination was reloaded or removed meanwhile.
    private func loadOnDemand(at index: Int, location: PageLocation) async -> Bool {
        guard !readyIndices.contains(index) else {
            return true
        }
        guard let view = addView(at: index) else {
            return false
        }
        let generation = generation
        await view.go(to: location, animated: false)
        await view.waitUntilShown()
        guard generation == self.generation, loadedViews[index] === view else {
            return false
        }
        readyIndices.insert(index)
        return true
    }

    #if DEBUG
    /// Shpindle 0178: set by `reloadAtIndex` until the reader moves, so the app's
    /// DEBUG perf log can time the open's neighbour loads apart from later ones.
    private var isInitialLoad = false

    /// Shpindle 0178: a neighbour spread (`offset` from the current one, in
    /// reading order) finished loading. Posted on the main actor; the app
    /// observes it only while benchmarking.
    private static func postNeighbourLoaded(offset: Int, initial: Bool) {
        NotificationCenter.default.post(
            name: Notification.Name("ShpindleReadiumNeighbourLoaded"), object: nil,
            userInfo: ["offset": offset, "initial": initial]
        )
    }
    #endif

    // MARK: - Navigation

    /// Go to the page view with given index.
    ///
    /// - Parameters:
    ///   - index: The index to move to.
    ///   - location: The location to move the future current page view to.
    /// - Returns: Whether the move is possible.
    public func goToIndex(_ index: Int, location: PageLocation, options: NavigatorGoOptions) async -> Bool {
        guard 0 ..< pageCount ~= index else {
            return false
        }

        let shouldAnimate = options.animated && !UIAccessibility.isReduceMotionEnabled

        if currentIndex == index {
            await scrollToView(at: index, location: location, animated: shouldAnimate)
        } else if abs(currentIndex - index) == 1 {
            let from = currentIndex
            guard await loadOnDemand(at: index, location: location), currentIndex == from else {
                // Reloaded, removed or moved elsewhere while waiting: a slide
                // from here would start from a stale page.
                return false
            }
            await slideToView(at: index, location: location, animated: shouldAnimate)
        } else {
            await fadeToView(at: index, location: location, animated: shouldAnimate)
        }
        return true
    }

    private func slideToView(at index: Int, location: PageLocation, animated: Bool) async {
        let fromOffset = scrollView.contentOffset
        let targetOffset = CGPoint(x: xOffsetForIndex(index), y: fromOffset.y)
        let translationX = fromOffset.x - targetOffset.x

        // We use a snapshot of the current view for two reasons:
        //
        // 1. The current view might get flushed when calling
        //    `setCurrentIndex()`, but we want to keep it on the screen during
        //    the animation.
        // 2. A workaround for visual glitches, see https://github.com/readium/swift-toolkit/issues/737#issuecomment-4090386881
        let snapshot = snapshotView(afterScreenUpdates: false)
        if let snapshot {
            snapshot.frame = bounds
            addSubview(snapshot)
        } else {
            log(.warning, "Could not take a snapshot before sliding to view at index \(index); page transition may flash")
        }

        isAnimatingContentOffset = true
        scrollView.isScrollEnabled = false

        defer {
            snapshot?.removeFromSuperview()
            isAnimatingContentOffset = false
            scrollView.isScrollEnabled = isScrollEnabled
        }

        setCurrentIndex(index, location: location)

        scrollView.contentOffset = fromOffset

        if animated {
            await animate(duration: 0.3) {
                snapshot?.transform = CGAffineTransform(translationX: translationX, y: 0)
                self.scrollView.contentOffset = targetOffset
            }
        } else {
            scrollView.contentOffset = targetOffset
        }

        // There are visual glitches when scrolling web views into view.
        // To prevent these, we keep the snapshot until the new page has drawn.
        // See https://github.com/readium/swift-toolkit/issues/737#issuecomment-4090386881
        if !animated {
            await waitForPaint(of: loadedViews[index])
        }
    }

    /// How the snapshot of a non-animated slide was released.
    enum SnapshotRelease: Equatable {
        /// The target page reported a drawn frame.
        case frame
        /// The target page did not report a frame within `frameReadyTimeout`.
        case timedOut
        /// The target page was still loading: upstream's fixed delay.
        case fixedDelay
    }

    /// Upper bound on waiting for the target page's frame, so a stuck web view
    /// can never keep the snapshot up.
    static let frameReadyTimeout: TimeInterval = 0.15
    /// Upstream's flat wait, kept for a page that is still loading.
    static let loadingPageDelay: TimeInterval = 0.1

    #if DEBUG
        /// The last non-animated slide's release path, for tests.
        private(set) var lastSnapshotRelease: SnapshotRelease?
        /// Called when a non-animated slide decides how to release its
        /// snapshot, before waiting: the target page and whether it is probed
        /// for a frame (else the fixed delay). For tests.
        var onSnapshotDecision: ((_ target: (UIView & PageView)?, _ probesFrame: Bool) -> Void)?
    #endif

    /// Shpindle (task 0179): ends the post-slide wait when the target page has
    /// painted instead of after a flat 0.1 s.
    private func waitForPaint(of view: (UIView & PageView)?) async {
        let release: SnapshotRelease
        let probes = view?.canSignalFrame == true
        #if DEBUG
            onSnapshotDecision?(view, probes)
        #endif
        if let view, probes {
            let outcome = await FrameReadyWait.run(timeout: Self.frameReadyTimeout) { [weak view] in
                await view?.nextFrame() ?? false
            }
            release = (outcome == .frame) ? .frame : .timedOut
        } else {
            try? await Task.sleep(seconds: Self.loadingPageDelay)
            release = .fixedDelay
        }
        #if DEBUG
            lastSnapshotRelease = release
        #endif
        if release == .timedOut {
            log(.warning, "Page did not report a frame within \(Self.frameReadyTimeout)s after sliding; removing the snapshot anyway")
        }
    }

    private func fadeToView(at index: Int, location: PageLocation, animated: Bool) async {
        func fade(to alpha: CGFloat) async {
            await animate(duration: animated ? 0.15 : 0) {
                self.alpha = alpha
            }
        }

        await fade(to: 0)
        await scrollToView(at: index, location: location, animated: false)
        await fade(to: 1)
    }

    private func scrollToView(at index: Int, location: PageLocation, animated: Bool) async {
        guard currentIndex != index else {
            if let view = currentView {
                await view.go(to: location, animated: animated)
            }
            return
        }

        scrollView.isScrollEnabled = isScrollEnabled
        setCurrentIndex(index, location: location)

        scrollView.scrollRectToVisible(CGRect(
            origin: CGPoint(
                x: xOffsetForIndex(index),
                y: scrollView.contentOffset.y
            ),
            size: scrollView.frame.size
        ), animated: animated)
    }

    private func animate(duration: TimeInterval, animations: @escaping () -> Void) async {
        if duration > 0 {
            await withCheckedContinuation { continuation in
                UIView.animate(
                    withDuration: duration,
                    animations: animations,
                    completion: { _ in
                        continuation.resume()
                    }
                )
            }
        } else {
            animations()
        }
    }
}

extension PaginationView: UIScrollViewDelegate {
    // We disable the scroll once the user releases the drag to prevent scrolling through more than 1 resource at a
    // time. Otherwise, because the pagination view's scroll view would have the focus during the scroll gesture, the
    // scrollable content of the resources would be skipped.
    // Note: using this approach might provide a better experience:
    // https://oleb.net/blog/2014/05/scrollviews-inside-scrollviews/

    public func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        scrollView.isScrollEnabled = false
    }

    public func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        scrollView.isScrollEnabled = isScrollEnabled
    }

    public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            scrollView.isScrollEnabled = isScrollEnabled
        }
    }

    public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        // A programmatic slide animation sets isScrollEnabled = false and drives the
        // content offset directly. If a delegate callback fires during or just after
        // that window it could call setCurrentIndex with a stale offset, so we bail out.
        guard !isAnimatingContentOffset else { return }

        scrollView.isScrollEnabled = isScrollEnabled

        let currentOffset = (readingProgression == .rtl)
            ? scrollView.contentSize.width - (scrollView.contentOffset.x + scrollView.frame.width)
            : scrollView.contentOffset.x

        let newIndex = Int(round(currentOffset / scrollView.frame.width))
        setCurrentIndex(newIndex)
    }
}
