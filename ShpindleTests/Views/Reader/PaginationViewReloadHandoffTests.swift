// Purpose: Task 0212 — a reload of Readium's `PaginationView` (a rotation that
// turns two-page spreads on or off, a settings change) keeps the page the
// reader was looking at on screen until the reloaded page is shown at its
// place, instead of leaving the screen blank (the app used to cover it). The
// outgoing page takes no touches and goes when the new one is shown, fails,
// is replaced by another reload, the pagination is removed, or a time limit
// runs out. A turn asked for while the new page is still loading waits for it.
//
// Uses the stand-in pages of `PaginationViewPreloadTests`: they finish loading
// only when a test says so.
//
// @coordinates-with: Readium/Sources/Navigator/Toolkit/PaginationView.swift,
//   ShpindleTests/Views/Reader/PaginationViewPreloadTests.swift

#if canImport(UIKit)
import Testing
import UIKit
@_spi(ShpindleTesting) import ReadiumNavigator

@MainActor
@Suite("PaginationView reload handoff (task 0212)", .serialized)
struct PaginationViewReloadHandoffTests {
    typealias StubPage = PaginationViewPreloadTests.StubPage

    /// Keeps every page it made (the preload tests' delegate keeps only the
    /// newest per index, and a reload makes the same index again).
    final class Delegate: @preconcurrency PaginationViewDelegate {
        var made: [StubPage] = []
        var showsLater = false

        func paginationView(_ paginationView: PaginationView, pageViewAtIndex index: Int) -> (UIView & PageView)? {
            let page = StubPage(index: index)
            page.showsLater = showsLater
            made.append(page)
            return page
        }

        func paginationViewDidUpdateViews(_ paginationView: PaginationView) {}

        func paginationView(_ paginationView: PaginationView, positionCountAtIndex index: Int) -> Int { 1 }
    }

    /// What a waiting turn got back.
    final class TurnResult {
        var value: Bool?
    }

    private static var window: UIWindow?
    private let delegate = Delegate()

    private func makePagination() throws -> PaginationView {
        // No neighbours: each reload makes exactly one page.
        let pagination = PaginationView(
            frame: CGRect(x: 0, y: 0, width: 390, height: 600),
            preloadPreviousPositionCount: 0,
            preloadNextPositionCount: 0,
            isScrollEnabled: true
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

    private func settle(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0 ..< 2000 {
            if condition() { return }
            await Task.yield()
        }
        Issue.record("never happened: \(what)")
        throw CancellationError()
    }

    /// The `n`th page made, once it is waiting to load.
    private func loading(_ n: Int) async throws -> StubPage {
        try await settle("page \(n) asked for") { delegate.made.count > n && delegate.made[n].isAwaitingLoad }
        return delegate.made[n]
    }

    /// Opens at index 3 and shows the page.
    private func openShown(_ pagination: PaginationView) async throws -> StubPage {
        pagination.reloadAtIndex(3, location: .start, pageCount: 6, readingProgression: .ltr)
        let page = try await loading(0)
        page.finishLoading()
        #expect(page.isShown)
        return page
    }

    private func isOnScreen(_ page: StubPage, in pagination: PaginationView) -> Bool {
        page.isDescendant(of: pagination)
    }

    // MARK: - Handoff

    @Test func reloadKeepsTheShownPageUpUntilTheNewOneIsShown() async throws {
        let pagination = try makePagination()
        let old = try await openShown(pagination)

        delegate.showsLater = true
        pagination.reloadAtIndex(3, location: .start, pageCount: 6, readingProgression: .ltr)
        let new = try await loading(1)

        // Still drawn, over the new page, and inert.
        #expect(isOnScreen(old, in: pagination))
        #expect(!old.hasStoppedLoading, "the outgoing page keeps its content while it is up")
        #expect(old.superview === pagination, "above the pages' scroll view, so it hides the loading page")
        #expect(pagination.subviews.last === old)
        #expect(!old.isUserInteractionEnabled)
        #expect(old.accessibilityElementsHidden)
        #expect(pagination.loadedViews[pagination.currentIndex] === new)
        #expect(!pagination.loadedViews.values.contains { $0 === old })

        // Moved to its place but not shown yet: the old page stays.
        new.finishLoading()
        for _ in 0 ..< 50 { await Task.yield() }
        #expect(isOnScreen(old, in: pagination))

        new.show()
        try await settle("the outgoing page goes once the new one is shown") { !isOnScreen(old, in: pagination) }
        #expect(old.hasStoppedLoading, "removed pages are cleared as before")
        #expect(isOnScreen(new, in: pagination))
    }

    @Test func outgoingPageFollowsTheNewSize() async throws {
        let pagination = try makePagination()
        let old = try await openShown(pagination)
        delegate.showsLater = true
        pagination.reloadAtIndex(3, location: .start, pageCount: 6, readingProgression: .ltr)
        _ = try await loading(1)

        #expect(old.frame == pagination.bounds)
        pagination.frame = CGRect(x: 0, y: 0, width: 844, height: 390)
        pagination.layoutIfNeeded()
        #expect(old.frame == pagination.bounds, "a rotation relays the outgoing page out at the new size")
    }

    @Test func aPageThatWasNeverShownIsNotKept() async throws {
        let pagination = try makePagination()
        delegate.showsLater = true
        pagination.reloadAtIndex(3, location: .start, pageCount: 6, readingProgression: .ltr)
        let first = try await loading(0)

        pagination.reloadAtIndex(3, location: .start, pageCount: 6, readingProgression: .ltr)
        _ = try await loading(1)
        #expect(!isOnScreen(first, in: pagination), "a transparent page has nothing to keep on screen")
    }

    @Test func aSecondReloadKeepsTheShownPageAndDropsTheUnshownOne() async throws {
        // Rotating there and back before the first reload is shown.
        let pagination = try makePagination()
        let old = try await openShown(pagination)
        delegate.showsLater = true
        pagination.reloadAtIndex(3, location: .start, pageCount: 6, readingProgression: .ltr)
        let middle = try await loading(1)

        pagination.reloadAtIndex(3, location: .start, pageCount: 6, readingProgression: .ltr)
        let newest = try await loading(2)
        #expect(!isOnScreen(middle, in: pagination))
        #expect(isOnScreen(old, in: pagination))

        // The dropped reload's page can no longer take the old one down.
        middle.show()
        for _ in 0 ..< 50 { await Task.yield() }
        #expect(isOnScreen(old, in: pagination))

        newest.finishLoading()
        newest.show()
        try await settle("the outgoing page goes") { !isOnScreen(old, in: pagination) }
    }

    @Test func aFailedLoadTakesTheOutgoingPageDown() async throws {
        let pagination = try makePagination()
        let old = try await openShown(pagination)
        delegate.showsLater = true
        pagination.reloadAtIndex(3, location: .start, pageCount: 6, readingProgression: .ltr)
        let new = try await loading(1)

        new.fail()
        try await settle("the outgoing page goes") { !isOnScreen(old, in: pagination) }
    }

    @Test func theOutgoingPageGoesAfterTheTimeLimit() async throws {
        let pagination = try makePagination()
        pagination.reloadHandoffTimeout = 0
        let old = try await openShown(pagination)
        delegate.showsLater = true
        pagination.reloadAtIndex(3, location: .start, pageCount: 6, readingProgression: .ltr)
        _ = try await loading(1)

        try await settle("the outgoing page goes") { !isOnScreen(old, in: pagination) }
    }

    @Test func removingThePaginationTakesTheOutgoingPageDown() async throws {
        let pagination = try makePagination()
        let old = try await openShown(pagination)
        delegate.showsLater = true
        pagination.reloadAtIndex(3, location: .start, pageCount: 6, readingProgression: .ltr)
        _ = try await loading(1)

        pagination.removeFromSuperview()
        #expect(old.superview == nil)
        #expect(old.hasStoppedLoading)
    }

    // MARK: - Turns during the handoff

    @Test func aTurnWaitsForTheReloadedPageToShow() async throws {
        let pagination = try makePagination()
        _ = try await openShown(pagination)
        delegate.showsLater = true
        pagination.reloadAtIndex(3, location: .start, pageCount: 6, readingProgression: .ltr)
        let new = try await loading(1)

        let result = TurnResult()
        Task { result.value = await pagination.waitForCurrentPageLoad() }
        for _ in 0 ..< 50 { await Task.yield() }
        #expect(result.value == nil, "a turn waits while the reloaded page loads")

        new.finishLoading()
        for _ in 0 ..< 50 { await Task.yield() }
        #expect(result.value == nil, "moved to its place but not shown yet")
        new.show()
        try await settle("the wait ends") { result.value != nil }
        #expect(result.value == true)
    }

    @Test func aTurnFromAPageThatFailedToLoadStillGoes() async throws {
        let pagination = try makePagination()
        _ = try await openShown(pagination)
        delegate.showsLater = true
        pagination.reloadAtIndex(3, location: .start, pageCount: 6, readingProgression: .ltr)
        let new = try await loading(1)

        let result = TurnResult()
        Task { result.value = await pagination.waitForCurrentPageLoad() }
        for _ in 0 ..< 50 { await Task.yield() }
        new.fail()
        try await settle("the wait ends") { result.value != nil }
        #expect(result.value == true, "the reader can still turn away from a chapter that did not load")
    }

    @Test func aTurnWaitingAcrossAnotherReloadIsDropped() async throws {
        let pagination = try makePagination()
        _ = try await openShown(pagination)
        delegate.showsLater = true
        pagination.reloadAtIndex(3, location: .start, pageCount: 6, readingProgression: .ltr)
        _ = try await loading(1)

        let result = TurnResult()
        Task { result.value = await pagination.waitForCurrentPageLoad() }
        for _ in 0 ..< 50 { await Task.yield() }
        pagination.reloadAtIndex(3, location: .start, pageCount: 6, readingProgression: .ltr)
        try await settle("the wait ends") { result.value != nil }
        #expect(result.value == false)
    }

    @Test func aTurnFromAShownPageDoesNotWait() async throws {
        let pagination = try makePagination()
        _ = try await openShown(pagination)
        #expect(await pagination.waitForCurrentPageLoad())
    }
}
#endif

#if canImport(UIKit)
extension PaginationViewPreloadTests.StubPage: @preconcurrency ShownStatePageView {
    public var isPageShown: Bool { isShown }
}
#endif
