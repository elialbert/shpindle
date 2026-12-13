// Task 0179: a non-animated move to the next spread keeps Readium's snapshot up
// until the new page reports a frame, never longer than the timeout.

import Testing
import UIKit
@_spi(ShpindleTesting) @testable import ReadiumNavigator

@MainActor
@Suite("PaginationView — snapshot release after a non-animated move")
struct PaginationViewFrameReadyTests {
    /// A page whose frame report is scripted by the test.
    private final class FakePage: UIView, @MainActor PageView {
        var canSignalFrame: Bool
        var frameReports: Bool
        private(set) var frameRequests = 0

        init(canSignalFrame: Bool, frameReports: Bool) {
            self.canSignalFrame = canSignalFrame
            self.frameReports = frameReports
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        func go(to location: PageLocation, animated: Bool) async {}

        func nextFrame() async -> Bool {
            frameRequests += 1
            if frameReports { return true }
            // Never answers in time; ends only when the wait gives up on it.
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            return false
        }
    }

    @MainActor private final class Pages: @MainActor PaginationViewDelegate {
        let pages: [FakePage]
        init(_ pages: [FakePage]) { self.pages = pages }
        func paginationView(_ paginationView: PaginationView, pageViewAtIndex index: Int) -> (UIView & PageView)? {
            pages[index]
        }
        func paginationViewDidUpdateViews(_ paginationView: PaginationView) {}
        func paginationView(_ paginationView: PaginationView, positionCountAtIndex index: Int) -> Int { 1 }
    }

    private func makeView(_ pages: Pages) throws -> (PaginationView, UIWindow) {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let view = PaginationView(
            frame: window.bounds, preloadPreviousPositionCount: 1,
            preloadNextPositionCount: 1, isScrollEnabled: true
        )
        view.delegate = pages
        window.addSubview(view)
        window.isHidden = false
        view.reloadAtIndex(0, location: .start, pageCount: pages.pages.count, readingProgression: .ltr)
        view.layoutIfNeeded()
        return (view, window)
    }

    /// Waits until both spreads are in the scroll view (they load on a task).
    private func waitForLoadedViews(_ view: PaginationView, count: Int) async throws {
        for _ in 0 ..< 200 where view.loadedViews.count < count {
            await Task.yield()
        }
        try #require(view.loadedViews.count == count)
        view.layoutIfNeeded()
    }

    @Test func stuckPageStillGetsTheSnapshotRemovedAtTheTimeout() async throws {
        let target = FakePage(canSignalFrame: true, frameReports: false)
        let pages = Pages([FakePage(canSignalFrame: true, frameReports: true), target])
        let (view, window) = try makeView(pages)
        defer { window.isHidden = true }
        try await waitForLoadedViews(view, count: 2)
        let before = view.subviews.count

        let moved = await view.goToIndex(1, location: .start, options: .init(animated: false))

        #expect(moved)
        #expect(view.currentIndex == 1)
        #expect(target.frameRequests == 1)
        #expect(view.lastSnapshotRelease == .timedOut)
        #expect(view.subviews.count == before, "the snapshot must not stay on screen")
    }

    @Test func pageThatPaintsReleasesTheSnapshotOnItsFrame() async throws {
        let target = FakePage(canSignalFrame: true, frameReports: true)
        let pages = Pages([FakePage(canSignalFrame: true, frameReports: true), target])
        let (view, window) = try makeView(pages)
        defer { window.isHidden = true }
        try await waitForLoadedViews(view, count: 2)
        let before = view.subviews.count

        _ = await view.goToIndex(1, location: .start, options: .init(animated: false))

        #expect(target.frameRequests == 1)
        #expect(view.lastSnapshotRelease == .frame)
        #expect(view.subviews.count == before)
    }

    @Test func pageStillLoadingKeepsTheFixedDelay() async throws {
        let target = FakePage(canSignalFrame: false, frameReports: true)
        let pages = Pages([FakePage(canSignalFrame: true, frameReports: true), target])
        let (view, window) = try makeView(pages)
        defer { window.isHidden = true }
        try await waitForLoadedViews(view, count: 2)
        let before = view.subviews.count

        _ = await view.goToIndex(1, location: .start, options: .init(animated: false))

        #expect(target.frameRequests == 0)
        #expect(view.lastSnapshotRelease == .fixedDelay)
        #expect(view.subviews.count == before)
    }

    @Test func frameWaitReturnsAtTheTimeoutWhenThePageNeverAnswers() async {
        let outcome = await FrameReadyWait.run(timeout: 0.05) {
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            return false
        }
        #expect(outcome == .timedOut)
    }

    @Test func frameWaitLeavesAFailedReportToTheTimeout() async {
        let outcome = await FrameReadyWait.run(timeout: 0.05) { false }
        #expect(outcome == .timedOut)
    }

    @Test func frameWaitReturnsOnTheFrame() async {
        let outcome = await FrameReadyWait.run(timeout: 10) { true }
        #expect(outcome == .frame)
    }

    // MARK: - Probe bridge (review round 1: a never-answering probe must not
    // keep the caller or the spread alive)

    /// Stands in for the spread view the probe runs on.
    private final class Spread {}

    @MainActor
    private final class Watch {
        weak var spread: Spread?
        var started = false
    }

    /// Stands in for WebKit: holds the completion handler, answers late or never.
    @MainActor
    private final class Bridge {
        var pending: ((Bool) -> Void)?
        func waitUntilCalled() async throws {
            for _ in 0 ..< 1000 where pending == nil { await Task.yield() }
            try #require(pending != nil)
        }
    }

    @Test func probeThatIgnoresCancellationReturnsAtOnceAndReleasesTheSpread() async throws {
        let bridge = Bridge()
        let watch = Watch()
        let task = Task { @MainActor () -> Bool in
            let spread = Spread()
            watch.spread = spread
            return await CancellableCallback.value(default: false) { resume in
                _ = spread
                bridge.pending = resume
            }
        }
        try await bridge.waitUntilCalled()
        task.cancel()
        let value = await task.value
        #expect(value == false)
        #expect(watch.spread == nil, "the abandoned completion must not keep the spread alive")
        bridge.pending?(true) // late answer: ignored, no double resume
    }

    @Test func lateCompletionAfterTheTimeoutIsIgnored() async throws {
        let bridge = Bridge()
        let watch = Watch()
        let outcome = await FrameReadyWait.run(timeout: 0.05) {
            let spread = Spread()
            watch.spread = spread
            return await CancellableCallback.value(default: false) { resume in
                _ = spread
                bridge.pending = resume
            }
        }
        #expect(outcome == .timedOut)
        for _ in 0 ..< 1000 where watch.spread != nil { await Task.yield() }
        #expect(watch.spread == nil, "the timed-out probe task must finish and release the spread")
        bridge.pending?(true)
        await Task.yield()
    }

    @Test func probeAnsweringInTimeReturnsItsValue() async throws {
        let bridge = Bridge()
        let task = Task { @MainActor () -> Bool in
            await CancellableCallback.value(default: false) { resume in bridge.pending = resume }
        }
        try await bridge.waitUntilCalled()
        bridge.pending?(true)
        bridge.pending?(false) // a second answer is ignored
        #expect(await task.value == true)
    }

    @Test func cancellingTheCallerEndsTheFrameWaitAtOnce() async throws {
        let bridge = Bridge()
        let task = Task { @MainActor in
            await FrameReadyWait.run(timeout: 600) {
                await CancellableCallback.value(default: false) { resume in bridge.pending = resume }
            }
        }
        try await bridge.waitUntilCalled()
        task.cancel()
        #expect(await task.value == .timedOut)
    }

    @Test func alreadyCancelledCallerDoesNotStartTheProbe() async {
        let watch = Watch()
        let task = Task { @MainActor () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            return await CancellableCallback.value(default: false) { _ in watch.started = true }
        }
        #expect(await task.value == false)
        #expect(!watch.started)
    }
}
