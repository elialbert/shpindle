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

    /// Shpindle 0178: returns `true` once the page is visible (it may move to
    /// its location before it is shown), or `false` once it will never show
    /// (its load failed, or it was removed). A page that will never load must
    /// also return from `go(to:)` instead of waiting for the load.
    func waitUntilShown() async -> Bool

    /// Whether the page has live content that can report a drawn frame
    /// (`nextFrame()`). False while it is still loading.
    var canSignalFrame: Bool { get }

    /// Returns `true` once the page has drawn a frame after this call, or
    /// `false` if it could not tell. Shpindle (task 0179).
    func nextFrame() async -> Bool
}

@_spi(ShpindleTesting) public extension PageView {
    func waitUntilShown() async -> Bool { true }
}

/// Shpindle 0212: a page held through a rotation and kept on screen after
/// the reload, until the reloaded page is shown (see
/// `PaginationView.holdCurrentPageForReload()` and `reloadAtIndex`).
@_spi(ShpindleTesting) public protocol OutgoingPageView {
    /// Keeps the page's own layout as it is (a rotation also changes the
    /// safe area, which would relay it out), or lets it follow again.
    func setLayoutHeld(_ held: Bool)
    /// The page is no longer the navigator's: it is only drawn.
    func willStayAsOutgoingPage()
}

/// Shpindle 0212: whether a page has been shown (a page that is still
/// transparent has nothing to keep on screen; pages that do not say are), or
/// will never be (its load failed, or it was removed).
@_spi(ShpindleTesting) public protocol LoadStatePageView {
    var isPageShown: Bool { get }
    var hasStoppedLoading: Bool { get }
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

    /// Shpindle 0178: the view left its superview; load loops stop and queued
    /// work is dropped until the next `reloadAtIndex`.
    private var isTornDown = false

    /// Shpindle 0178: the host asked for the held neighbours; they load once
    /// the current page is also shown.
    private var isNeighbourReleaseRequested = false

    /// Shpindle 0178: how long a turn waits for a neighbour that is not loaded
    /// yet before giving up and staying on the current page.
    public var onDemandLoadTimeout: TimeInterval = 10

    /// Shpindle 0212: the page that was on screen before the last reload,
    /// drawn over the pagination until the reloaded current page is shown,
    /// at the size it was laid out at (`outgoingSize`).
    private var outgoingView: UIView?
    private var outgoingSize: CGSize = .zero
    /// Shpindle 0212: the current page, held at its size until the reload
    /// announced by `holdCurrentPageForReload()` takes it over.
    private var heldView: UIView?
    private var heldSize: CGSize = .zero
    private var heldTimeoutTask: Task<Void, Never>?
    /// Shpindle 0212: takes `outgoingView` down if its replacement has not
    /// shown within `reloadHandoffTimeout`.
    private var outgoingTimeoutTask: Task<Void, Never>?
    /// Shpindle 0212: turns waiting for the current page (see
    /// `waitForCurrentPageLoad()`); resumed when it is shown or will not be,
    /// and on a reload, a move or removal (each waiter then checks again).
    private let currentPageWaiters = CancellableWaiters<Void>()

    /// Shpindle 0212: the longest the outgoing page stays up after a reload.
    /// The reloaded page shows within about a second (a spread load and the
    /// layout settle, bounded at 1 s); a loaded machine can take longer.
    public var reloadHandoffTimeout: TimeInterval = 5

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
        // Shpindle 0212: the outgoing page is not relaid out at the new size
        // (it would pass through intermediate layouts while the bounds rotate):
        // it keeps its layout, centred and scaled down to fit.
        if let outgoingView {
            Self.place(outgoingView, size: outgoingSize, centeredIn: bounds)
        }

        guard !loadedViews.isEmpty else {
            scrollView.contentSize = bounds.size
            return
        }

        let size = scrollView.bounds.size
        scrollView.contentSize = CGSize(width: size.width * CGFloat(pageCount), height: size.height)

        for (index, view) in loadedViews {
            let frame = CGRect(origin: CGPoint(x: xOffsetForIndex(index), y: 0), size: size)
            if view === heldView {
                // Shpindle 0212: kept at its size until the reload takes it.
                Self.place(view, size: heldSize, centeredIn: frame)
            } else {
                view.frame = frame
            }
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
            // Shpindle 0178: stop the load loops for good; a loop released
            // from a removed spread's wait must not create new spreads.
            isTornDown = true
            loadQueue.removeAll()
            loadPagesTask?.cancel()
            removeOutgoingView()
            releaseHeldView()
            currentPageWaiters.resumeAll(())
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

        // Shpindle 0212: upstream removed every page at once, so the screen
        // stayed blank until the reloaded page had loaded and settled at its
        // place (about a second on a rotation; the app covered it). The page
        // on screen now stays up, inert, until the new one is shown.
        keepOutgoing(loadedViews[currentIndex])
        releaseHeldView()
        for (_, view) in loadedViews where view !== outgoingView {
            view.removeFromSuperview()
        }
        loadedViews.removeAll()
        readyIndices.removeAll()
        inFlight.removeAll()
        generation += 1
        loadQueue.removeAll()
        isTornDown = false

        setCurrentIndex(index, location: location)
        #if DEBUG
        isInitialLoad = true
        #endif
        startOutgoingTimeout()
        currentPageWaiters.resumeAll(())
    }

    // MARK: - Reload handoff (Shpindle 0212)

    /// Keeps `view` on screen over the pagination if it has been shown. A
    /// page already kept from an earlier reload stays instead: the reload
    /// in between was never shown, so it is still what the reader sees.
    private func keepOutgoing(_ view: (UIView & PageView)?) {
        guard outgoingView == nil, let view, Self.isShown(view) else {
            return
        }
        // The size it was laid out at: held since the rotation began, or now.
        let size = (view === heldView) ? heldSize : view.bounds.size
        guard size.width > 0, size.height > 0 else {
            return
        }
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        view.autoresizingMask = []
        // Above the scroll view, so it hides the page loading underneath.
        addSubview(view)
        outgoingView = view
        outgoingSize = size
        Self.place(view, size: size, centeredIn: bounds)
        // After the move: a spread re-enables its messages when it is added.
        (view as? OutgoingPageView)?.setLayoutHeld(true)
        (view as? OutgoingPageView)?.willStayAsOutgoingPage()
    }

    /// Lays `view` out at `size`, centred in `rect` and scaled down to fit.
    private static func place(_ view: UIView, size: CGSize, centeredIn rect: CGRect) {
        let scale = min(1, rect.width / size.width, rect.height / size.height)
        view.transform = CGAffineTransform(scaleX: scale, y: scale)
        view.bounds = CGRect(origin: .zero, size: size)
        view.center = CGPoint(x: rect.midX, y: rect.midY)
    }

    /// Shpindle 0212: the size is about to change in a way that reloads the
    /// pages (a rotation toggling two-page spreads; the reload follows on the
    /// next turn of the main queue, after UIKit has applied the new size).
    /// The current page keeps the size and layout it has until then, so the
    /// reader's page is never relaid out for a layout that is thrown away,
    /// and the reload keeps it up as the outgoing page. Without a reload
    /// within `reloadHandoffTimeout`, it takes the new size after all.
    public func holdCurrentPageForReload() {
        guard
            heldView == nil, outgoingView == nil,
            let view = currentView, Self.isShown(view),
            view.bounds.width > 0, view.bounds.height > 0
        else {
            return
        }
        heldView = view
        heldSize = view.bounds.size
        (view as? OutgoingPageView)?.setLayoutHeld(true)
        let timeout = reloadHandoffTimeout
        heldTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(seconds: timeout)
            guard let self, !Task.isCancelled else {
                return
            }
            self.releaseHeldView()
        }
    }

    private func releaseHeldView() {
        heldTimeoutTask?.cancel()
        heldTimeoutTask = nil
        guard let view = heldView else {
            return
        }
        heldView = nil
        if view !== outgoingView {
            view.transform = .identity
            (view as? OutgoingPageView)?.setLayoutHeld(false)
            setNeedsLayout()
        }
    }

    private static func isShown(_ view: UIView & PageView) -> Bool {
        (view as? LoadStatePageView)?.isPageShown ?? true
    }

    /// The outgoing page goes when the reloaded current page is shown or
    /// will not be (`currentPageDidSettle`), when the reader moves elsewhere
    /// (`setCurrentIndex`), or after `reloadHandoffTimeout`. A newer reload
    /// restarts the time limit.
    private func startOutgoingTimeout() {
        outgoingTimeoutTask?.cancel()
        outgoingTimeoutTask = nil
        guard outgoingView != nil else {
            return
        }
        let generation = generation
        let timeout = reloadHandoffTimeout
        outgoingTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(seconds: timeout)
            guard let self, !Task.isCancelled, generation == self.generation else {
                return
            }
            self.log(.warning, "The reloaded page did not show within \(timeout)s; removing the outgoing page")
            self.removeOutgoingView()
        }
    }

    /// The current page loaded by the load loop is shown, or will never be.
    private func currentPageDidSettle() {
        removeOutgoingView()
        currentPageWaiters.resumeAll(())
    }

    private func removeOutgoingView() {
        outgoingTimeoutTask?.cancel()
        outgoingTimeoutTask = nil
        outgoingView?.removeFromSuperview()
        outgoingView = nil
    }

    /// Shpindle 0212: waits while the current page is loading, at most
    /// `onDemandLoadTimeout`. A turn asked for right after a reload waits
    /// here: the page it would move from is still loading (the one on screen
    /// is the outgoing page). Returns false when the pagination was reloaded
    /// or removed meanwhile, or the caller was cancelled: the turn would act
    /// on a page the reader has not seen. A page that failed or timed out
    /// returns true, so the reader can still turn away from it.
    public func waitForCurrentPageLoad() async -> Bool {
        let generation = generation
        let index = currentIndex
        let deadline = Date().addingTimeInterval(onDemandLoadTimeout)
        while !isCurrentPageWaitOver(generation: generation, index: index), Date() < deadline {
            let left = deadline.timeIntervalSinceNow
            let outcome = await PageLoadWait.run(timeout: left) { [weak self] in
                // Checked again where the waiter registers: the page may have
                // settled (and resumed no one) before this task ran. Both on
                // the main actor, with no suspension in between.
                guard let self, !self.isCurrentPageWaitOver(generation: generation, index: index) else {
                    return true
                }
                await self.currentPageWaiters.wait(cancelledValue: ())
                return true
            }
            guard outcome == .shown, generation == self.generation, currentIndex == index, !isTornDown else {
                break
            }
        }
        return !Task.isCancelled && !isTornDown && generation == self.generation && currentIndex == index
    }

    /// Shpindle 0212: a turn waiting since `generation` at `index` need wait
    /// no longer: the page is ready or settled, or the pagination moved,
    /// reloaded or was removed.
    private func isCurrentPageWaitOver(generation: Int, index: Int) -> Bool {
        readyIndices.contains(currentIndex) || isPageSettled
            || generation != self.generation || currentIndex != index || isTornDown
    }

    /// Shpindle 0212: the load loop has finished with the current page: it
    /// is shown, or failed (a turn may then still move away from it).
    private var isPageSettled: Bool {
        guard let view = currentView else {
            return false
        }
        guard let state = view as? LoadStatePageView else {
            return false
        }
        return state.isPageShown || state.hasStoppedLoading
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

        // Shpindle 0212: the reader moved on (a reload calls this with no
        // pages loaded): the page kept from before the reload is not theirs.
        if !isEmpty {
            removeOutgoingView()
            currentPageWaiters.resumeAll(())
        }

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

    /// Shpindle 0178: the host is done with the open; load the neighbours held
    /// back by `holdsNeighbourPreload` as soon as the current page is shown
    /// (at once if it already is). Does nothing without a hold.
    public func releaseNeighbourPreload() {
        guard loadQueue.holdsNeighbours else {
            return
        }
        isNeighbourReleaseRequested = true
        releaseHeldNeighboursIfShown()
    }

    /// Releases the held neighbours once both the host asked for them and the
    /// current page is shown (it reports its location before that).
    private func releaseHeldNeighboursIfShown() {
        guard
            loadQueue.holdsNeighbours,
            isNeighbourReleaseRequested,
            readyIndices.contains(currentIndex),
            !isTornDown
        else {
            return
        }
        loadQueue.releaseNeighbours()
        // A running loop carries on with the neighbours.
        if runningLoads == 0, window != nil {
            loadPages()
        }
    }

    private func loadPages() {
        guard !isTornDown else {
            return
        }
        loadPagesTask.replace { @MainActor in
            await loadQueuedPages()
            guard !isTornDown else {
                return
            }
            delegate?.paginationViewDidUpdateViews(self)
        }
    }

    private var loadPagesTask: Task<Void, Never>?

    /// Loads the queued pages in order. Several loops may run (see `runningLoads`).
    private func loadQueuedPages() async {
        runningLoads += 1
        defer { runningLoads -= 1 }

        while !isTornDown, let entry = loadQueue.popNext() {
            guard inFlight[entry.index] != entry.location, let view = addView(at: entry.index) else {
                continue
            }
            let generation = generation
            inFlight[entry.index] = entry.location
            await WaiterShield.ignoringCancellation { await view.go(to: entry.location, animated: false) }
            if generation == self.generation, inFlight[entry.index] == entry.location {
                inFlight[entry.index] = nil
            }
            if isTornDown {
                return
            }
            if entry.index == currentIndex {
                // The current page reports its location once moved: the host's
                // restore overlaps the spread's settle before it shows.
                markReadyWhenShown(view, at: entry.index, generation: generation)
                continue
            }
            let shown = await WaiterShield.ignoringCancellation { await view.waitUntilShown() }
            if isTornDown {
                return
            }
            guard generation == self.generation, loadedViews[entry.index] === view else {
                continue
            }
            guard shown else {
                // Failed: drop it so a turn to it starts a fresh load.
                discardView(at: entry.index)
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

    // Shpindle 0192: the preload loop's waits use `WaiterShield.ignoringCancellation`. Page
    // waiters leave when their task is cancelled; a loop that `loadPages()` replaced (or a
    // window removal cancelled) must still wait for its spread as before, or it would clear
    // `inFlight` early and discard a spread that is still loading. Only turns
    // (`loadOnDemand`) give up their waits on cancellation.

    /// Counts `view` as ready for turns once it is shown, unless it was
    /// replaced or the pagination reloaded meanwhile.
    /// `generation`: the loop's, from before it awaited the move (Shpindle
    /// 0212: a loop that resumes after a reload must not report the old page).
    private func markReadyWhenShown(_ view: UIView & PageView, at index: Int, generation: Int) {
        Task { @MainActor [weak self, weak view] in
            let shown = await view?.waitUntilShown() == true
            guard let self, generation == self.generation else {
                return
            }
            // Shpindle 0212: shown or not, the reloaded page is done with.
            if index == self.currentIndex {
                self.currentPageDidSettle()
            }
            guard shown, let view, self.loadedViews[index] === view else {
                return
            }
            self.readyIndices.insert(index)
            self.releaseHeldNeighboursIfShown()
        }
    }

    /// Removes a page view that failed to load, so the next use reloads it.
    private func discardView(at index: Int) {
        guard index != currentIndex, let view = loadedViews.removeValue(forKey: index) else {
            return
        }
        readyIndices.remove(index)
        view.removeFromSuperview()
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
    /// - Returns: false when the page failed to load, did not show within
    ///   `onDemandLoadTimeout`, the caller was cancelled, or the pagination was
    ///   reloaded or removed meanwhile. The turn then keeps the current page.
    private func loadOnDemand(at index: Int, location: PageLocation) async -> Bool {
        guard !readyIndices.contains(index) else {
            return true
        }
        guard !isTornDown, let view = addView(at: index) else {
            return false
        }
        let generation = generation
        let outcome = await PageLoadWait.run(timeout: onDemandLoadTimeout) { [weak view] in
            guard let view else {
                return false
            }
            await view.go(to: location, animated: false)
            return await view.waitUntilShown()
        }
        guard generation == self.generation, loadedViews[index] === view else {
            return false
        }
        switch outcome {
        case .shown:
            readyIndices.insert(index)
            return true
        case .failed:
            discardView(at: index)
            return false
        case .timedOut:
            // Still loading: keep it, a later turn or the preload may finish it.
            log(.warning, "Page \(index) did not show within \(onDemandLoadTimeout)s; staying on the current page")
            return false
        }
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

    /// Shpindle 0178: waits for a page load with a time limit and the
    /// caller's cancellation, returning as soon as either ends it. The load
    /// task is cancelled but not awaited past the return; a page releases it
    /// when it loads, fails or is removed.
    @MainActor
    enum PageLoadWait {
        enum Outcome: Equatable {
            /// The page loaded and is shown.
            case shown
            /// The page will never show (failed or removed).
            case failed
            /// The time ran out or the caller was cancelled first.
            case timedOut
        }

        static func run(timeout: TimeInterval, load: @escaping @MainActor () async -> Bool) async -> Outcome {
            let gate = Gate()
            return await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
                    gate.continuation = continuation
                    if Task.isCancelled {
                        gate.finish(.timedOut)
                        return
                    }
                    gate.loadTask = Task { @MainActor in
                        gate.finish(await load() ? .shown : .failed)
                    }
                    gate.timeoutTask = Task { @MainActor in
                        try? await Task.sleep(seconds: timeout)
                        gate.finish(.timedOut)
                    }
                }
            } onCancel: {
                Task { @MainActor in gate.finish(.timedOut) }
            }
        }

        @MainActor
        private final class Gate {
            var continuation: CheckedContinuation<Outcome, Never>?
            var loadTask: Task<Void, Never>?
            var timeoutTask: Task<Void, Never>?

            func finish(_ outcome: Outcome) {
                guard let continuation else {
                    return
                }
                self.continuation = nil
                loadTask?.cancel()
                timeoutTask?.cancel()
                loadTask = nil
                timeoutTask = nil
                continuation.resume(returning: outcome)
            }
        }
    }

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
