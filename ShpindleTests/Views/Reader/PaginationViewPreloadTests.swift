// Purpose: Task 0178 — the order in which Readium's `PaginationView` loads
// spreads: the current one first, then the following, then the preceding ones,
// never the same spread twice at once; with a hold, only the current one until
// the host releases the neighbours and the current one is shown. A turn that
// outruns the preload waits for its page (no slide to a blank one); a reload,
// removal, failed load, timeout or cancellation while it waits voids the turn
// and keeps the current page. Removal stops the load loops for good.
//
// Stand-in pages finish loading only when a test says so, so each step is
// checked in order without timing anything.
//
// @coordinates-with: Readium/Sources/Navigator/Toolkit/PaginationView.swift,
//   Readium/Sources/Navigator/Toolkit/SpreadLoadQueue.swift

#if canImport(UIKit)
import Testing
import UIKit
@_spi(ShpindleTesting) import ReadiumNavigator

@MainActor
@Suite("PaginationView neighbour preload (task 0178)", .serialized)
struct PaginationViewPreloadTests {
    /// A page that is "loading" until `finishLoading()`. With `showsLater`, it
    /// is moved then but shown only on `show()`, as a reflowable spread settles
    /// its layout after the move. Like `EPUBSpreadView`, removal (`clear()`) or
    /// `fail()` releases its waiters: `go(to:)` returns and `waitUntilShown()`
    /// returns false.
    final class StubPage: UIView, @preconcurrency PageView {
        let index: Int
        private(set) var goCalls: [PageLocation] = []
        private let goWaiters = CancellableWaiters<Void>()
        private(set) var isLoaded = false
        var showsLater = false
        private let showWaiters = CancellableWaiters<Bool>()
        private(set) var isShown = false
        private(set) var hasStoppedLoading = false

        init(index: Int) {
            self.index = index
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        var isAwaitingLoad: Bool { goWaiters.count > 0 }
        var pendingWaiterCount: Int { goWaiters.count + showWaiters.count }

        func go(to location: PageLocation, animated: Bool) async {
            goCalls.append(location)
            guard !isLoaded, !hasStoppedLoading else { return }
            await goWaiters.wait(cancelledValue: ())
        }

        func waitUntilShown() async -> Bool {
            if isShown { return true }
            if hasStoppedLoading { return false }
            return await showWaiters.wait(cancelledValue: false)
        }

        override func willMove(toSuperview newSuperview: UIView?) {
            super.willMove(toSuperview: newSuperview)
            if newSuperview == nil { stopLoading() }
        }

        /// The web view's navigation failed.
        func fail() { stopLoading() }

        private func stopLoading() {
            hasStoppedLoading = true
            releaseGo()
            showWaiters.resumeAll(false)
        }

        private func releaseGo() {
            goWaiters.resumeAll(())
        }

        var isAwaitingShow: Bool { showWaiters.count > 0 }

        // Task 0179's frame probe: never offered, so slides keep the fixed delay.
        var canSignalFrame: Bool { false }
        func nextFrame() async -> Bool { false }

        func finishLoading() {
            isLoaded = true
            releaseGo()
            if !showsLater { show() }
        }

        func show() {
            isShown = true
            showWaiters.resumeAll(true)
        }
    }

    final class StubDelegate: @preconcurrency PaginationViewDelegate {
        var pages: [Int: StubPage] = [:]
        /// Indices in the order their page views were asked for.
        var created: [Int] = []
        var positionsPerSpread = 1
        var updates = 0

        func paginationView(_ paginationView: PaginationView, pageViewAtIndex index: Int) -> (UIView & PageView)? {
            created.append(index)
            let page = StubPage(index: index)
            pages[index] = page
            return page
        }

        func paginationViewDidUpdateViews(_ paginationView: PaginationView) {
            updates += 1
        }

        func paginationView(_ paginationView: PaginationView, positionCountAtIndex index: Int) -> Int {
            positionsPerSpread
        }
    }

    /// The window of the test before, hidden when the next one starts.
    private static var window: UIWindow?

    private let delegate = StubDelegate()

    private func makePagination(
        holds: Bool, previous: Int = 2, next: Int = 2, positionsPerSpread: Int = 1
    ) throws -> PaginationView {
        delegate.positionsPerSpread = positionsPerSpread
        let pagination = PaginationView(
            frame: CGRect(x: 0, y: 0, width: 390, height: 600),
            preloadPreviousPositionCount: previous,
            preloadNextPositionCount: next,
            isScrollEnabled: true,
            holdsNeighbourPreload: holds
        )
        pagination.delegate = delegate
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        Self.window?.isHidden = true
        let window = UIWindow(windowScene: scene)
        window.frame = pagination.frame
        window.addSubview(pagination)
        window.isHidden = false
        Self.window = window
        return pagination
    }

    /// Lets the pagination's main-actor tasks run until `condition` holds.
    private func settle(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0 ..< 2000 {
            if condition() { return }
            await Task.yield()
        }
        Issue.record("never happened: \(what)")
        throw CancellationError()
    }

    private func page(_ index: Int) throws -> StubPage {
        try #require(delegate.pages[index], "page \(index) was never created")
    }

    /// Delegate updates so far, once the current page was asked for. Adding the
    /// view to its window runs an (empty) load loop that also reports, before it.
    private func updatesOnceLoading() async throws -> Int {
        try await settle("current page asked for") { !delegate.created.isEmpty }
        return delegate.updates
    }

    /// Finishes each page in turn as it is asked for.
    private func loadAll(expecting count: Int, from first: Int = 0) async throws {
        for step in first ..< count {
            try await settle("page \(step + 1) of \(count) asked for") {
                delegate.created.count > step && delegate.pages[delegate.created[step]]?.isAwaitingLoad == true
            }
            delegate.pages[delegate.created[step]]?.finishLoading()
        }
    }

    // MARK: - Load order

    @Test func loadsCurrentThenFollowingThenPreceding() async throws {
        let pagination = try makePagination(holds: false)
        pagination.reloadAtIndex(5, location: .end, pageCount: 10, readingProgression: .ltr)
        let updates = try await updatesOnceLoading()
        #expect(delegate.created.first == 5)

        try await loadAll(expecting: 5)
        try await settle("delegate told") { delegate.updates > updates }
        #expect(delegate.created == [5, 6, 7, 4, 3])
        #expect(try page(5).goCalls == [.end])
        #expect(try page(6).goCalls == [.start])
        #expect(try page(7).goCalls == [.start])
        #expect(try page(4).goCalls == [.end])
        #expect(try page(3).goCalls == [.end])
    }

    @Test func preloadCountsAreInPositions() async throws {
        // 3 positions a spread: 6 ahead is two spreads, 2 behind is one.
        let pagination = try makePagination(holds: false, previous: 2, next: 6, positionsPerSpread: 3)
        pagination.reloadAtIndex(5, location: .start, pageCount: 10, readingProgression: .ltr)
        let updates = try await updatesOnceLoading()
        try await loadAll(expecting: 4)
        try await settle("delegate told") { delegate.updates > updates }
        #expect(delegate.created == [5, 6, 7, 4])
    }

    @Test func zeroCountsLoadOnlyTheCurrentSpread() async throws {
        let pagination = try makePagination(holds: false, previous: 0, next: 0)
        pagination.reloadAtIndex(0, location: .start, pageCount: 3, readingProgression: .ltr)
        let updates = try await updatesOnceLoading()
        try await loadAll(expecting: 1)
        try await settle("delegate told") { delegate.updates > updates }
        #expect(delegate.created == [0])
    }

    // MARK: - Hold

    @Test func holdLoadsOnlyTheCurrentSpreadUntilReleased() async throws {
        let pagination = try makePagination(holds: true)
        pagination.reloadAtIndex(5, location: .start, pageCount: 10, readingProgression: .ltr)
        let updates = try await updatesOnceLoading()
        try await loadAll(expecting: 1)

        // The loops end after the current page, so the navigator still reports
        // its location (the host shows the page, then releases).
        try await settle("delegate told") { delegate.updates > updates }
        for _ in 0 ..< 50 { await Task.yield() }
        #expect(delegate.created == [5])
        #expect(pagination.loadedViews.keys.sorted() == [5])

        let held = delegate.updates
        pagination.releaseNeighbourPreload()
        try await loadAll(expecting: 5, from: 1)
        try await settle("delegate told again") { delegate.updates > held }
        #expect(delegate.created == [5, 6, 7, 4, 3])
        #expect(pagination.loadedViews.keys.sorted() == [3, 4, 5, 6, 7])
    }

    @Test func theCurrentSpreadReportsOnceMovedWithoutWaitingToBeShown() async throws {
        // The host's restore (line fit) overlaps Readium's settle before the
        // spread shows: the location must not wait for the show.
        let pagination = try makePagination(holds: true)
        pagination.reloadAtIndex(5, location: .end, pageCount: 10, readingProgression: .ltr)
        try await settle("current loading") { delegate.pages[5]?.isAwaitingLoad == true }
        // Any loop with nothing to load (held) has reported by now.
        for _ in 0 ..< 50 { await Task.yield() }
        let updates = delegate.updates
        let current = try page(5)
        current.showsLater = true
        current.finishLoading()
        try await settle("delegate told before the show") { delegate.updates > updates }
        #expect(!current.isShown)
        current.show()
    }

    @Test func releaseWhileTheCurrentSpreadLoadsLoadsEachNeighbourOnce() async throws {
        let pagination = try makePagination(holds: true)
        pagination.reloadAtIndex(5, location: .start, pageCount: 10, readingProgression: .ltr)
        let updates = try await updatesOnceLoading()
        try await settle("current loading") { delegate.pages[5]?.isAwaitingLoad == true }

        pagination.releaseNeighbourPreload()
        pagination.releaseNeighbourPreload() // idempotent
        try await loadAll(expecting: 5)
        try await settle("delegate told") { delegate.updates > updates }
        #expect(delegate.created == [5, 6, 7, 4, 3])
        for index in delegate.created {
            #expect(try page(index).goCalls.count == 1, "page \(index)")
        }
    }

    @Test func twoLoopsNeverLoadTheSameSpreadToTheSamePlaceAtOnce() async throws {
        let pagination = try makePagination(holds: false)
        pagination.reloadAtIndex(5, location: .start, pageCount: 10, readingProgression: .ltr)
        // The open's loops load the current and the next spread at once.
        try await settle("current and next loading together") {
            delegate.pages[5]?.isAwaitingLoad == true && delegate.pages[6]?.isAwaitingLoad == true
        }
        try page(5).finishLoading()
        try page(6).finishLoading()
        try await settle("7 and 4 loading") {
            delegate.pages[7]?.isAwaitingLoad == true && delegate.pages[4]?.isAwaitingLoad == true
        }

        // A turn queues 7 (still .start) and 4 (still .end) again while they load.
        let turned = await pagination.goToIndex(6, location: .start, options: .init(animated: false))
        #expect(turned)
        try await settle("8 asked for") { delegate.pages[8]?.isAwaitingLoad == true }
        #expect(try page(7).goCalls == [.start])
        #expect(try page(4).goCalls == [.end])

        try page(7).finishLoading()
        try page(4).finishLoading()
        try page(8).finishLoading()
        for _ in 0 ..< 50 { await Task.yield() }
        #expect(try page(7).goCalls == [.start])
        #expect(try page(4).goCalls == [.end])
        #expect(delegate.created.filter { $0 == 7 }.count == 1)
    }

    // MARK: - Turns that outrun the preload

    @Test func forwardTurnBeforeTheNeighbourLoadedWaitsForIt() async throws {
        let pagination = try makePagination(holds: true)
        pagination.reloadAtIndex(5, location: .start, pageCount: 10, readingProgression: .ltr)
        try await loadAll(expecting: 1)

        var result: Bool?
        let turn = Task { @MainActor in
            result = await pagination.goToIndex(6, location: .start, options: .init(animated: false))
        }
        try await settle("next page loads on demand") { delegate.pages[6]?.isAwaitingLoad == true }
        for _ in 0 ..< 50 { await Task.yield() }
        // Still on the loaded page: no slide to one that is not laid out.
        #expect(result == nil)
        #expect(pagination.currentIndex == 5)

        try page(6).finishLoading()
        await turn.value
        #expect(result == true)
        #expect(pagination.currentIndex == 6)
        #expect(try page(6).goCalls.first == .start)
    }

    @Test func backwardTurnBeforeTheNeighbourLoadedOpensItAtTheEnd() async throws {
        let pagination = try makePagination(holds: true)
        pagination.reloadAtIndex(5, location: .start, pageCount: 10, readingProgression: .ltr)
        try await loadAll(expecting: 1)

        var result: Bool?
        let turn = Task { @MainActor in
            result = await pagination.goToIndex(4, location: .end, options: .init(animated: false))
        }
        try await settle("previous page loads on demand") { delegate.pages[4]?.isAwaitingLoad == true }
        #expect(pagination.currentIndex == 5)
        try page(4).finishLoading()
        await turn.value
        #expect(result == true)
        #expect(pagination.currentIndex == 4)
        #expect(try page(4).goCalls.first == .end)
    }

    @Test func turnWaitsUntilThePageIsShownNotJustMoved() async throws {
        let pagination = try makePagination(holds: true)
        pagination.reloadAtIndex(5, location: .start, pageCount: 10, readingProgression: .ltr)
        try await loadAll(expecting: 1)

        var result: Bool?
        let turn = Task { @MainActor in
            result = await pagination.goToIndex(4, location: .end, options: .init(animated: false))
        }
        try await settle("previous page loads on demand") { delegate.pages[4]?.isAwaitingLoad == true }
        let previous = try page(4)
        previous.showsLater = true
        previous.finishLoading()
        try await settle("moved, waiting to be shown") { previous.isAwaitingShow }
        for _ in 0 ..< 50 { await Task.yield() }
        #expect(result == nil)
        #expect(pagination.currentIndex == 5)

        previous.show()
        await turn.value
        #expect(result == true)
        #expect(pagination.currentIndex == 4)
    }

    @Test func turnToAPreloadedNeighbourDoesNotLoadItAgainFirst() async throws {
        let pagination = try makePagination(holds: false)
        pagination.reloadAtIndex(5, location: .start, pageCount: 10, readingProgression: .ltr)
        let updates = try await updatesOnceLoading()
        try await loadAll(expecting: 5)
        try await settle("delegate told") { delegate.updates > updates }

        let turned = await pagination.goToIndex(6, location: .start, options: .init(animated: false))
        #expect(turned)
        #expect(pagination.currentIndex == 6)
        // The turn reused the loaded page (its queue re-`go` is the only extra call).
        #expect(delegate.created.filter { $0 == 6 }.count == 1)
    }

    @Test func turnWhileTheNeighbourIsStillPreloadingWaitsForThatLoad() async throws {
        let pagination = try makePagination(holds: false)
        pagination.reloadAtIndex(5, location: .start, pageCount: 10, readingProgression: .ltr)
        try await loadAll(expecting: 1)
        try await settle("next page preloading") { delegate.pages[6]?.isAwaitingLoad == true }

        var result: Bool?
        let turn = Task { @MainActor in
            result = await pagination.goToIndex(6, location: .start, options: .init(animated: false))
        }
        for _ in 0 ..< 50 { await Task.yield() }
        #expect(result == nil)
        #expect(pagination.currentIndex == 5)
        try page(6).finishLoading()
        await turn.value
        #expect(result == true)
        #expect(delegate.created.filter { $0 == 6 }.count == 1)
    }

    @Test func reloadWhileATurnWaitsVoidsTheTurn() async throws {
        let pagination = try makePagination(holds: true)
        pagination.reloadAtIndex(5, location: .start, pageCount: 10, readingProgression: .ltr)
        try await loadAll(expecting: 1)

        var result: Bool?
        let turn = Task { @MainActor in
            result = await pagination.goToIndex(6, location: .start, options: .init(animated: false))
        }
        try await settle("next page loads on demand") { delegate.pages[6]?.isAwaitingLoad == true }
        let stale = try page(6)

        // A settings change reloads the spreads while the turn waits; the
        // removed page releases the turn (nothing finishes its load).
        pagination.reloadAtIndex(2, location: .start, pageCount: 10, readingProgression: .ltr)
        await turn.value
        #expect(result == false)
        #expect(stale.hasStoppedLoading)
        #expect(pagination.currentIndex == 2)
        #expect(pagination.loadedViews[6] == nil)
    }

    @Test func removalWhileATurnWaitsVoidsTheTurn() async throws {
        let pagination = try makePagination(holds: true)
        pagination.reloadAtIndex(5, location: .start, pageCount: 10, readingProgression: .ltr)
        try await loadAll(expecting: 1)

        var result: Bool?
        let turn = Task { @MainActor in
            result = await pagination.goToIndex(6, location: .start, options: .init(animated: false))
        }
        try await settle("next page loads on demand") { delegate.pages[6]?.isAwaitingLoad == true }

        // The reader closes while the turn waits; nothing finishes the load.
        pagination.removeFromSuperview()
        await turn.value
        #expect(result == false)
        #expect(pagination.currentIndex == 5)
        #expect(pagination.loadedViews.isEmpty)
    }

    // MARK: - Failure, timeout, cancellation (review round 1)

    @Test func failedNeighbourLoadEndsTheTurnOnTheCurrentPage() async throws {
        let pagination = try makePagination(holds: true)
        pagination.reloadAtIndex(5, location: .start, pageCount: 10, readingProgression: .ltr)
        try await loadAll(expecting: 1)

        var result: Bool?
        let turn = Task { @MainActor in
            result = await pagination.goToIndex(6, location: .start, options: .init(animated: false))
        }
        try await settle("next page loads on demand") { delegate.pages[6]?.isAwaitingLoad == true }
        let failed = try page(6)
        failed.fail()
        await turn.value
        #expect(result == false)
        #expect(pagination.currentIndex == 5)
        // The failed page is dropped, so the next turn loads a fresh one.
        #expect(pagination.loadedViews[6] == nil)

        let retry = Task { @MainActor in
            await pagination.goToIndex(6, location: .start, options: .init(animated: false))
        }
        try await settle("fresh page asked for") {
            delegate.pages[6] !== failed && delegate.pages[6]?.isAwaitingLoad == true
        }
        try page(6).finishLoading()
        #expect(await retry.value)
        #expect(pagination.currentIndex == 6)
    }

    @Test func turnGivesUpWhenTheNeighbourNeverShows() async throws {
        let pagination = try makePagination(holds: true)
        pagination.onDemandLoadTimeout = 0.05
        pagination.reloadAtIndex(5, location: .start, pageCount: 10, readingProgression: .ltr)
        try await loadAll(expecting: 1)

        // Page 6 never loads and never reports a failure.
        let turned = await pagination.goToIndex(6, location: .start, options: .init(animated: false))
        #expect(!turned)
        #expect(pagination.currentIndex == 5)
    }

    @Test func cancelledTurnStaysOnTheCurrentPage() async throws {
        let pagination = try makePagination(holds: true)
        pagination.reloadAtIndex(5, location: .start, pageCount: 10, readingProgression: .ltr)
        try await loadAll(expecting: 1)

        let turn = Task { @MainActor in
            await pagination.goToIndex(6, location: .start, options: .init(animated: false))
        }
        try await settle("next page loads on demand") { delegate.pages[6]?.isAwaitingLoad == true }
        turn.cancel()
        #expect(await turn.value == false)
        #expect(pagination.currentIndex == 5)
    }

    @Test func failedNeighbourPreloadIsDroppedAndTheLoopGoesOn() async throws {
        let pagination = try makePagination(holds: false)
        pagination.reloadAtIndex(5, location: .start, pageCount: 10, readingProgression: .ltr)
        try await settle("current and next loading together") {
            delegate.pages[5]?.isAwaitingLoad == true && delegate.pages[6]?.isAwaitingLoad == true
        }
        try page(5).finishLoading()
        try page(6).fail()
        try await settle("7 asked for") { delegate.pages[7] != nil }
        // The loop that loaded 5 asks for 7 while the one waiting on 6 is still
        // to resume and drop it: wait for the drop itself, not for its order.
        try await settle("6 dropped") { pagination.loadedViews[6] == nil }
        #expect(pagination.loadedViews[6] == nil)
    }

    @Test func removalStopsTheLoadLoopsAndDropsQueuedSpreads() async throws {
        let pagination = try makePagination(holds: false)
        pagination.reloadAtIndex(5, location: .start, pageCount: 10, readingProgression: .ltr)
        try await settle("current and next loading together") {
            delegate.pages[5]?.isAwaitingLoad == true && delegate.pages[6]?.isAwaitingLoad == true
        }
        let updates = delegate.updates

        // The reader closes: both loops are released by their removed pages.
        pagination.removeFromSuperview()
        for _ in 0 ..< 200 { await Task.yield() }
        #expect(delegate.created.sorted() == [5, 6], "no spread created after removal")
        #expect(pagination.loadedViews.isEmpty)
        #expect(delegate.updates == updates, "no update from a torn-down pagination")
    }

    @Test func holdReleasedBeforeTheCurrentSpreadShowsWaitsForTheShow() async throws {
        let pagination = try makePagination(holds: true)
        pagination.reloadAtIndex(5, location: .start, pageCount: 10, readingProgression: .ltr)
        try await settle("current loading") { delegate.pages[5]?.isAwaitingLoad == true }
        let current = try page(5)
        current.showsLater = true
        current.finishLoading()

        // The host releases at its first uncovered location, before the show.
        pagination.releaseNeighbourPreload()
        for _ in 0 ..< 200 { await Task.yield() }
        #expect(delegate.created == [5])

        current.show()
        try await settle("next asked for once shown") { delegate.pages[6] != nil }
        #expect(delegate.created.first == 5)
    }

    // MARK: - Cancel-aware waiters (task 0192)

    @Test func timedOutTurnLeavesNoWaiterBehindAndLaterFailureIsHarmless() async throws {
        let pagination = try makePagination(holds: true)
        pagination.onDemandLoadTimeout = 0.05
        pagination.reloadAtIndex(5, location: .start, pageCount: 10, readingProgression: .ltr)
        try await loadAll(expecting: 1)

        for _ in 0 ..< 3 {
            #expect(await pagination.goToIndex(6, location: .start, options: .init(animated: false)) == false)
            // The stalled spread is kept, but the timed-out turn's waiters are gone.
            try await settle("timed-out turn's waiters removed") { delegate.pages[6]?.pendingWaiterCount == 0 }
        }
        // A later failure or load has nobody left to resume twice.
        try page(6).fail()
        try await settle("no waiter after failure") { delegate.pages[6]?.pendingWaiterCount == 0 }
        try page(6).finishLoading()
        #expect(try page(6).pendingWaiterCount == 0)
    }

    @Test func cancelledTurnLeavesNoWaiterBehind() async throws {
        let pagination = try makePagination(holds: true)
        pagination.reloadAtIndex(5, location: .start, pageCount: 10, readingProgression: .ltr)
        try await loadAll(expecting: 1)

        let turn = Task { @MainActor in
            await pagination.goToIndex(6, location: .start, options: .init(animated: false))
        }
        try await settle("next page loads on demand") { delegate.pages[6]?.isAwaitingLoad == true }
        turn.cancel()
        #expect(await turn.value == false)
        try await settle("waiter removed") { delegate.pages[6]?.pendingWaiterCount == 0 }
        try page(6).fail()
        #expect(try page(6).pendingWaiterCount == 0)
    }

    @Test func aCancelledWaiterDoesNotStopTheSharedLoadForOthers() async throws {
        let waiters = CancellableWaiters<Bool>()
        let cancelled = Task { @MainActor in await waiters.wait(cancelledValue: false) }
        let kept = Task { @MainActor in await waiters.wait(cancelledValue: false) }
        while waiters.count < 2 { await Task.yield() }
        cancelled.cancel()
        #expect(await cancelled.value == false)
        #expect(waiters.count == 1)
        waiters.resumeAll(true)
        #expect(await kept.value == true)
        #expect(waiters.count == 0)
        waiters.resumeAll(true) // nothing left: no double resume
    }

    @Test func aWaiterCancelledBeforeItRegistersReturnsWithoutWaiting() async throws {
        let waiters = CancellableWaiters<Bool>()
        let task = Task { @MainActor () -> Bool in
            while !Task.isCancelled { await Task.yield() }
            return await waiters.wait(cancelledValue: false)
        }
        task.cancel()
        #expect(await task.value == false)
        #expect(waiters.count == 0)
    }

    @Test func releaseThenLateCancelResumesOnce() async throws {
        let waiters = CancellableWaiters<Bool>()
        let task = Task { @MainActor in await waiters.wait(cancelledValue: false) }
        while waiters.count < 1 { await Task.yield() }
        waiters.resumeAll(true)
        task.cancel()
        #expect(await task.value == true)
        await Task.yield()
        #expect(waiters.count == 0)
    }

    @Test func aShieldedWaitKeepsWaitingWhenItsTaskIsCancelled() async throws {
        let waiters = CancellableWaiters<Bool>()
        let loop = Task { @MainActor in
            await WaiterShield.ignoringCancellation { await waiters.wait(cancelledValue: false) }
        }
        while waiters.count < 1 { await Task.yield() }
        loop.cancel()
        for _ in 0 ..< 20 { await Task.yield() }
        #expect(waiters.count == 1)
        waiters.resumeAll(true)
        #expect(await loop.value == true)
    }
}
#endif
