// Purpose: Feature #42 Phase 1 WI-9a — navigation wiring for the Readium EPUB
// host: page-turn (`.readerNextPage` / `.readerPreviousPage`) + jump
// (`.readerNavigateToLocator`) intents drive the live
// `EPUBNavigatorViewController`. Extracted from `ReadiumEPUBHost.swift` to keep
// that file under the ~300-line budget; this file owns the host→coordinator
// indirection (`ReadiumNavCommander`) + the coordinator's nav methods.
//
// Host → coordinator indirection (the mirror of WI-6/WI-8 wiring):
// - WI-6 threads callbacks coordinator → host (`onLocationChange`,
//   `onNavigatorInitFailure`); WI-8 has the host own the `highlightAdapter` via
//   `@State` and the representable bind it to the navigator. Nav needs the
//   REVERSE of the WI-6 direction — host → coordinator — and follows the WI-8
//   ownership shape exactly: the host owns a `ReadiumNavCommander` via `@State`
//   and passes it into the representable; the coordinator registers its
//   navigator-backed handlers into the commander on `attach` and clears them on
//   `detach`. The host's `.onReceive` nav handlers call the commander, which
//   forwards to whatever live navigator is currently bound (or no-ops before
//   `attach` / after `detach`). This keeps the coordinator off the View struct
//   (it survives body recomputation) without the host holding the navigator
//   directly — the same decoupling WI-6/WI-8 use.
//
// Nav dispatch is `async` (Readium's `go*` are `async @MainActor`); the
// commander wraps each call in a `Task` so the synchronous `.onReceive` handler
// stays non-blocking. The async navigator call itself is device-verified (the
// concrete `EPUBNavigatorViewController` has no protocol seam to fake); the
// commander's bind/clear lifecycle + the pure locator mapping are unit-tested.
//
// @coordinates-with ReadiumEPUBHost.swift,
//   ReadiumEPUBReaderViewModel+Navigation.swift, ReaderNotifications.swift

#if canImport(UIKit)
import Foundation
import UIKit
import ReadiumShared
import ReadiumNavigator

/// Host-owned sink for reader navigation intents. The host holds it via `@State`
/// and posts page-turn / jump intents into it; the coordinator binds its
/// navigator-backed handlers on `attach` and clears them on `detach`. No-ops
/// when nothing is bound (before the navigator mounts / after teardown), so a
/// late notification can never reach a torn-down navigator.
@MainActor
final class ReadiumNavCommander {
    let linkHistory = ReadiumLinkHistoryRouter()
    /// Task 0159: saves `linkHistory` for this book. Set on open.
    var historyPersister: ReaderJumpHistoryPersister<ReadiumShared.Locator>?
    /// Task 0159: bumped when a book open starts and when the host goes away;
    /// an open installs its history only if no bump happened in between.
    var historySession = 0
    /// Task 0108: told about page turns (never jumps) so only they feed the speed estimate.
    let speedTracker = ReadingSpeedTracker()
    var onHistoryMove: (@MainActor (ReadiumHistoryDirection) -> Void)?
    var onForeground: (@MainActor () -> Void)?
    /// Task 0023: triggers re-measurement of the active spine's rendered screen pages
    /// after viewport resize, rotation, or typography changes.
    var onRefreshInkPagination: (@MainActor () -> Void)?
    /// Whether the navigator is presenting two pages side by side. The app keeps
    /// Readium's default spread preference (auto), which means landscape only.
    var isTwoPageLayout: (@MainActor () -> Bool)?
    /// The navigator's visible progression range per resource href (Readium's
    /// viewport, updated together with each reported location).
    var visibleProgressions: (@MainActor () -> [String: ClosedRange<Double>]?)?
    /// Task 0126: the first text on the page on screen. Where read aloud starts.
    var firstVisibleText: (@MainActor () async -> ReadAloudVisibleText?)?
    /// Task 0133: read aloud's follow-along on the page on screen.
    var readAloud: ReadAloudPageActions?
    /// Task 0182: the navigator's current location (the page on screen).
    var currentLocation: (@MainActor () -> ReadiumShared.Locator?)?
    /// Task 0182: the first words on the page on screen, without the read-aloud
    /// DEBUG checks (a bookmark saves them).
    var pageFirstText: (@MainActor () async -> ReadAloudVisibleText?)?
    /// Task 0182: runs a bookmark page probe (built off main) on the page on
    /// screen: one result per quote.
    var bookmarkQuotesOnPage: (@MainActor (ReadiumReaderCoordinator.BookmarkProbe) async
        -> [ReaderBookmarkVisibility.QuoteResult]?)?
    /// Task 0182: fixed layout (each visible resource is a whole page).
    var isFixedLayout: (@MainActor () -> Bool)?
    /// Task 0182: the Bookmarks tab's jump (progression, then the saved text's page).
    var navigateToBookmark: (@MainActor (
        ReadiumShared.Locator, ReadiumReaderCoordinator.BookmarkQuote, ReaderPerformance
    ) -> Void)?
    /// Set by the coordinator on `attach`; each forwards to the live navigator.
    /// `@MainActor @Sendable` so they survive the navigator-delegate boundary
    /// under `SWIFT_STRICT_CONCURRENCY = complete`.
    private var onNextPage: (@MainActor @Sendable () -> Void)?
    private var onPreviousPage: (@MainActor @Sendable () -> Void)?
    private var onNavigate: (@MainActor @Sendable (ReadiumShared.Locator) -> Void)?
    var tracedNavigate: (@MainActor (ReadiumShared.Locator, ReaderJumpSource, ReaderPerformance) -> Void)?
    private var onSeek: SeekHandler?
    typealias SeekHandler = @MainActor @Sendable (
        ReadiumShared.Locator, ReaderJumpSource, ReaderPerformance?, @escaping @MainActor () -> Void
    ) async -> Bool
    /// WI-8 (new-highlight): dismisses the navigator's live text selection after
    /// a highlight is created, so the native Readium edit menu clears with the
    /// popover. Bound by the coordinator on `attach`; no-op after `detach`.
    private var onClearSelection: (@MainActor @Sendable () -> Void)?

    init() {}

    /// Coordinator → commander binding. Called from `ReadiumReaderCoordinator.attach`.
    func bind(
        next: @escaping @MainActor @Sendable () -> Void,
        previous: @escaping @MainActor @Sendable () -> Void,
        navigate: @escaping @MainActor @Sendable (ReadiumShared.Locator) -> Void,
        clearSelection: @escaping @MainActor @Sendable () -> Void,
        seek: SeekHandler? = nil
    ) {
        onNextPage = next
        onPreviousPage = previous
        onNavigate = navigate
        onSeek = seek
        onClearSelection = clearSelection
    }

    /// Drops all handlers so a late intent no-ops after teardown. Called from
    /// `ReadiumReaderCoordinator.detach`.
    func clear() {
        onNextPage = nil
        onPreviousPage = nil
        onNavigate = nil
        tracedNavigate = nil
        onSeek = nil
        onClearSelection = nil
        onHistoryMove = nil
        onForeground = nil
        onRefreshInkPagination = nil
        isTwoPageLayout = nil
        visibleProgressions = nil
        firstVisibleText = nil
        readAloud = nil
        currentLocation = nil
        pageFirstText = nil
        bookmarkQuotesOnPage = nil
        isFixedLayout = nil
        navigateToBookmark = nil
        // Task 0159: the stacks outlive the navigator (they are the book's).
        linkHistory.cancelPending()
    }

    func nextPage() { onNextPage?() }
    func previousPage() { onPreviousPage?() }
    func navigate(to locator: ReadiumShared.Locator) { onNavigate?(locator) }
    /// Reports a rejected jump so the scrubber can restore the current position.
    /// `willGo` runs right before Readium is asked to move (see `performNavigation`).
    /// `source` is `.scrubber` for a released scrubber, `.goToPage` for Go to page.
    func seek(
        to locator: ReadiumShared.Locator, source: ReaderJumpSource = .scrubber,
        performance: ReaderPerformance, willGo: @escaping @MainActor () -> Void = {}
    ) async -> Bool {
        await onSeek?(locator, source, performance, willGo) ?? false
    }

    func clearSelection() { onClearSelection?() }
}

/// Task 0133: what read aloud's follow-along asks of the page on screen. Bound
/// by the coordinator on `attach`. See `ReadiumReaderCoordinator+ReadAloudFollow`.
struct ReadAloudPageActions {
    /// Where Readium is now (updated as soon as a turn finishes).
    let shown: @MainActor () -> ReadiumShared.Locator?
    /// Where the spoken sentence is relative to the page (the read-aloud
    /// bar's top in window points, if it is up).
    let place: @MainActor (TTSFollowSpan?, CGFloat?) async -> ReadAloudPlacement?
    /// Underlines a quote in the chapter of the given locator; nil clears.
    let underline: @MainActor (ReadAloudPlacement.Quote?, ReadiumShared.Locator?) -> Void
    /// One page forward, unless the check says the step is stale.
    let turnForward: @MainActor (@escaping @MainActor () -> Bool) async -> Bool
    /// Goes to a locator, else to the fallback; the check is asked again right
    /// before Readium moves.
    let jump: @MainActor (ReadiumShared.Locator?, ReadiumShared.Locator?, @escaping @MainActor () -> Bool) async -> Bool
}

// MARK: - Coordinator nav methods

extension ReadiumReaderCoordinator {

    /// Task 0206: the longest an in-chapter turn waits for its page's frame
    /// (the old flat wait plus the probe it used to follow, with a margin).
    static let turnFrameTimeout: TimeInterval = 0.05

    func goToNextPage() {
        PositionTrace.noteCommandTurn()
        pageTurns?.turn(.forward)
    }

    func goToPreviousPage() {
        PositionTrace.noteCommandTurn()
        pageTurns?.turn(.backward)
    }

    /// Builds the animated turn driver and the swipe recognizer that feeds it.
    func installPageTurns(on navigator: EPUBNavigatorViewController) {
        pageTurns = PageTurnDriver(
            host: navigator.view,
            turnPage: { [weak self] forward in
                // Resolved per turn so a detached reader drops it.
                guard let self, let navigator = boundNavigator,
                      navCommander?.linkHistory.isNavigating != true else { return false }
                // Task 0056: under the cover Readium may be on any page.
                if restoreTarget != nil, isPageCovered { return false }
                abandonRestore()
                _ = await restoreGo?.value
                // Instant underneath; `PageTurnDriver` supplies the animation.
                let trace = pageTurns?.navigationPerformance
                let originalURL = Self.pageWebView(in: navigator.view)?.url
                PositionTrace.refreshIntentForDriverTurn()
                trace?.mark("readiumStart")
                let options = NavigatorGoOptions(animated: false)
                navCommander?.speedTracker.turnStarted()
                let turned = forward
                    ? await navigator.goForward(options: options)
                    : await navigator.goBackward(options: options)
                navCommander?.speedTracker.turnEnded(turned: turned)
                trace?.mark("readiumEnd")
                PageTurnTrace.mark(.navigated)
                if turned {
                    if let originalURL, let destination = Self.pageWebView(in: navigator.view)?.url,
                       originalURL != destination {
                        trace?.classifyChapterTurn()
                        // Task 0206: Readium kept its snapshot up until the new spread drew.
                        pageTurnPaint.markPainted()
                    } else {
                        // Task 0206: wait for the page's next frame, overlapping the probe below.
                        let paintStart = CACurrentMediaTime()
                        pageTurnPaint.begin { [weak navigator] in
                            guard let navigator else { return false }
                            let outcome = await navigator.waitForNextFrame(timeout: Self.turnFrameTimeout)
                            if outcome == .frame {
                                trace?.metric("paintFrame", ms: (CACurrentMediaTime() - paintStart) * 1000)
                            } else {
                                trace?.record([outcome == .timedOut ? "paintTimedOut" : "paintUnavailable": 1])
                            }
                            return outcome != .unavailable
                        }
                    }
                    // Task 0026: switch the in-navigator ink layer to the new page
                    // before the driver paints and slides it in.
                    await probeDisplayedPageAfterTurn()
                }
                PageTurnTrace.mark(.probed)
                return turned
            },
            isRightToLeft: { [weak self] in self?.boundNavigator?.presentation.readingProgression == .rtl },
            awaitPaint: { [weak self] in await self?.pageTurnPaint.wait() },
            haptic: pageTurnHaptic
        )
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePageTurnPan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        navigator.view.addGestureRecognizer(pan)
        pageTurnPan = pan
        PageTurnTrace.observeTouches(in: navigator.view)
    }

    @objc private func handlePageTurnPan(_ pan: UIPanGestureRecognizer) {
        guard let navigator = boundNavigator, let pageTurns, !pageTurnPanSwallowed else { return }
        // Task 0183: swipes turn the page with the HUD up too, and leave it up. The HUD's
        // own controls sit above the navigator view, so their touches never reach this pan.
        let distance = pan.translation(in: pan.view).x
        let velocity = pan.velocity(in: pan.view).x
        let rtl = navigator.presentation.readingProgression == .rtl
        // Reduce Motion: no finger-following slide, just a cross-fade on release.
        // Task 0249: a drag that set off up or down the page is judged on release too: it is a
        // page turn only if it went more sideways than up or down overall.
        if UIAccessibility.isReduceMotionEnabled || pageTurnPanBeganVertical {
            let swipedLeft = distance < 0
            guard pan.state == .ended,
                  !pageTurnPanBeganVertical || abs(distance) > abs(pan.translation(in: pan.view).y),
                  PageTurnDriver.commitsDrag(
                      distance: distance, velocity: velocity, slideSign: swipedLeft ? -1 : 1
                  ) else { return }
            PositionTrace.noteIntent(.swipe(forward: swipedLeft != rtl, velocity: abs(velocity)))
            pageTurns.turn(swipedLeft != rtl ? .forward : .backward, swipe: true)
            return
        }
        switch pan.state {
        case .began:
            let direction: PageTurnAnimator.Direction = (velocity < 0) != rtl ? .forward : .backward
            pageTurnPanSign = PageTurnAnimator.slideSign(direction, rightToLeft: rtl)
            // Task 0206: no first-responder hand-off (0057's swipe workaround): Readium no
            // longer switches interaction off for an instant move, so the web view keeps it.
            PositionTrace.noteIntent(.swipe(forward: direction == .forward, velocity: abs(velocity)))
            pageTurns.beginDrag(direction)
            pageTurns.updateDrag(translationX: distance)
        case .changed:
            pageTurns.updateDrag(translationX: distance)
        case .ended:
            pageTurns.updateDrag(translationX: distance)
            let commits = PageTurnDriver.commitsDrag(
                distance: distance, velocity: velocity, slideSign: pageTurnPanSign)
            if !commits { PositionTrace.noteIntent(.swipeBackout) }
            pageTurns.endDrag(commit: commits)
        case .cancelled, .failed:
            PositionTrace.noteIntent(.swipeBackout)
            pageTurns.endDrag(commit: false)
        default:
            break
        }
    }

    /// Jumps to a Readium locator (TOC / bookmark / search result) via `go(to:)`.
    func navigate(
        to readiumLocator: ReadiumShared.Locator, source: ReaderJumpSource = .other,
        performance: ReaderPerformance? = nil
    ) {
        Task { [weak self] in
            guard let self else {
                performance?.finish(completed: false)
                return
            }
            _ = await performNavigation(to: readiumLocator, source: source, performance: performance)
        }
    }

    /// `origin` is where a link was tapped and `linkTap` numbers that tap (a
    /// newer tap drops this jump if it has not started); other jumps leave from wherever the
    /// navigator is when the jump starts. `willGo` runs right before Readium is
    /// asked to move, so a caller can tell this jump's relocation from earlier ones.
    func performNavigation(
        to locator: ReadiumShared.Locator, source: ReaderJumpSource,
        options: NavigatorGoOptions = NavigatorGoOptions(animated: true),
        origin: ReadiumShared.Locator? = nil,
        linkTap: ReadiumLinkTap? = nil,
        performance: ReaderPerformance? = nil,
        willGo: (@MainActor () -> Void)? = nil,
        shouldGo: (@MainActor () -> Bool)? = nil
    ) async -> Bool {
        let trace = performance ?? ReaderPerformance(source.performanceOperation)
        var completed = false
        defer { trace.finish(completed: completed) }
        // Other jumps during a jump are rejected; a tapped link waits its turn
        // (page-turn queue, then the history router) so the tap is not lost.
        guard !Task.isCancelled, let navigator = boundNavigator,
              source == .link || navCommander?.linkHistory.isNavigating != true else { return false }
        // Task 0159: read before `abandonRestore` clears it; it is where the
        // reader is meant to be (the saved place on open), so the jump's origin.
        let restoring = restoreTarget
        abandonRestore()
        completed = await afterPageTurns { [weak self] in
            // Re-checked: waiting for a turn in flight can outlive both.
            _ = await self?.restoreGo?.value
            guard !Task.isCancelled, let self, boundNavigator === navigator else { return false }
            trace.mark("queueEnd")
            guard let history = navCommander?.linkHistory else {
                // Task 0133: a queued read-aloud catch-up may have gone stale.
                guard shouldGo?() ?? true else { return false }
                PositionTrace.noteIntent(.programmatic(String(describing: source)))
                trace.mark("readiumStart")
                bumpBridgeGeneration()
                willGo?()
                let moved = await navigator.go(to: locator, options: options)
                trace.mark("readiumEnd")
                return moved
            }
            let target = navigator.publication.normalizeLocator(locator)
            return await history.jump(
                from: origin ?? jumpOrigin(in: navigator, restoring: restoring), to: target, source: source, tap: linkTap
            ) { [weak self] in
                guard let self, boundNavigator === navigator, !Task.isCancelled,
                      shouldGo?() ?? true else { return false }
                PositionTrace.noteIntent(.programmatic(String(describing: source)))
                trace.mark("readiumStart")
                bumpBridgeGeneration()
                willGo?()
                let moved = await navigator.go(to: target, options: options)
                trace.mark("readiumEnd")
                return moved
            }
        }
        return completed
    }

    /// Task 0159: where a jump leaves from. A restore that was under way when
    /// the jump began (`restoring`, captured before it was abandoned) wins: the
    /// page under the cover is not where the reader is. Otherwise Readium's
    /// `currentLocation`, which stays nil until its first page settles, then
    /// the last place delivered, then the start of the book.
    func jumpOrigin(
        in navigator: EPUBNavigatorViewController, restoring: ReadiumShared.Locator?
    ) -> ReadiumShared.Locator? {
        if let current = restoring ?? navigator.currentLocation ?? lastDeliveredLocation { return current }
        guard let first = navigator.publication.readingOrder.first else { return nil }
        return ReadiumShared.Locator(
            href: first.url(), mediaType: first.mediaType ?? .xhtml,
            locations: .init(progression: 0, totalProgression: 0))
    }

    func moveInHistory(_ direction: ReadiumHistoryDirection) {
        Task { [weak self] in
            // A move during a jump waits its turn in the router.
            guard let self, let navigator = boundNavigator,
                  let history = navCommander?.linkHistory,
                  direction == .back ? history.canGoBack : history.canGoForward else { return }
            let restoring = restoreTarget
            abandonRestore()
            await afterPageTurns { [weak self] in
                _ = await self?.restoreGo?.value
                guard self?.boundNavigator === navigator,
                      let origin = self?.jumpOrigin(in: navigator, restoring: restoring) else { return }
                await history.move(direction, from: origin) { target in
                    let publication = navigator.publication
                    let href = publication.normalizeLocator(target).href
                    guard let index = publication.readingOrder.firstIndexWithHREF(href) else { return false }
                    return publication.get(publication.readingOrder[index]) != nil
                } navigate: { target in
                    guard self?.boundNavigator === navigator else { return false }
                    self?.bumpBridgeGeneration()
                    PositionTrace.noteIntent(.programmatic(direction == .back ? "historyBack" : "historyForward"))
                    return await navigator.go(to: target, options: NavigatorGoOptions(animated: true))
                }
            }
        }
    }

    /// Every locator jump goes through here, so no earlier page turn or drag
    /// rollback can act on the destination.
    func afterPageTurns<T>(_ navigate: @MainActor () async -> T) async -> T {
        guard let pageTurns else { return await navigate() }
        return await pageTurns.jump(navigate)
    }

    /// WI-8 (new-highlight): clears the navigator's live text selection (a
    /// `SelectableNavigator` API) so the native Readium edit menu dismisses after
    /// a highlight is created. Synchronous (no async hop); no-op when no navigator
    /// is bound (weak — a deallocated navigator also reads nil).
    func clearActiveSelection() {
        boundNavigator?.clearSelection()
    }
}
extension ReadiumReaderCoordinator: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard InkDrawModeGestureGate.allowsPageTurnSwipe(isDrawModeActive: isDrawModeActive) else {
            return false
        }
        guard let pan = pageTurnPan, gestureRecognizer === pan,
              let navigator = boundNavigator, !navigator.presentation.scroll else { return false }
        let velocity = pan.velocity(in: pan.view)
        let horizontal = abs(velocity.x) > abs(velocity.y)
        // Declining a drag hands it to the web view's own paging, which turns the page on any
        // sideways drift and names no source. So a drag that is not a page turn is held here
        // and turns nothing, instead of being declined.
        // Task 0228: a sheet sliding away (the note sheet's Save) lets touches through to
        // the page. Checked before the selection: Save is still clearing the note's selection.
        if let cover = ReaderPresentationGate.coveringController(of: navigator.view) {
            if horizontal {
                log.notice(
                    "page-turn swipe ignored: \(String(describing: type(of: cover)), privacy: .public) over the reader, dismissing=\(cover.isBeingDismissed, privacy: .public)")
            }
            pageTurnPanSwallowed = true
            return true
        }
        // With text selected the web view keeps the drag (a selection handle, or its own
        // paging, which clears the selection). A sideways one is named for the trace.
        guard navigator.currentSelection == nil else {
            pageTurnPanSwallowed = false
            if horizontal {
                let rtl = navigator.presentation.readingProgression == .rtl
                PositionTrace.noteIntent(.swipe(forward: (velocity.x < 0) != rtl, velocity: abs(velocity.x)))
            }
            return false
        }
        // A zoomed fixed-layout page pans up and down in its own scroll view.
        if !horizontal, isZoomedFixedLayout(navigator) {
            pageTurnPanSwallowed = false
            return false
        }
        // Task 0249: a swipe up the page (a missed home swipe, a thumb on its way to the lock
        // button) leans over as it goes; it turned the page just as the app went inactive.
        // It is judged by its whole path when the finger lifts (`handlePageTurnPan`).
        pageTurnPanSwallowed = false
        pageTurnPanBeganVertical = !horizontal
        return true
    }

    /// PR #257 review: the fixed-layout page on screen is zoomed past its fit. A reflowable
    /// page never counts: declining its up/down drags is what turned pages (task 0249).
    private func isZoomedFixedLayout(_ navigator: EPUBNavigatorViewController) -> Bool {
        guard navigator.publication.metadata.layout == .fixed,
              let scrollView = Self.pageWebView(in: navigator.view)?.scrollView else { return false }
        // The margin absorbs rounding of the page's fit scale.
        return scrollView.zoomScale > scrollView.minimumZoomScale + 0.01
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // Give horizontal page-turn gestures priority over Readium's outer
        // pagination scroll view and the WebKit scroll views inside it.
        guard gestureRecognizer === pageTurnPan,
              let readerView = gestureRecognizer.view,
              let scrollView = otherGestureRecognizer.view as? UIScrollView else { return false }
        return scrollView.isDescendant(of: readerView)
            && otherGestureRecognizer === scrollView.panGestureRecognizer
    }
}

#endif
