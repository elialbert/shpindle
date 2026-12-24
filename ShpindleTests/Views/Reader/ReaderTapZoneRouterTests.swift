// Purpose: Tests for ReaderTapZoneRouter — the side-tap → page-turn producer
// restored after Bug #239 (feature #54 WI-3 deleted the previous TapZoneOverlay
// mount, leaving every native reader's `.readerNextPage` / `.readerPreviousPage`
// observer dead).
//
// The router maps a tap's x-coordinate + the current layout preference to a
// concrete TapAction, and the `dispatchAndPost` overload broadcasts the result
// over NotificationCenter (the existing notification names every native reader
// container already observes).
//
// Invariants under test:
// - In .paged layout, side zones post .readerNextPage / .readerPreviousPage; the
//   center zone posts .readerContentTapped.
// - In .scroll layout (and when layout is nil), every zone posts only
//   .readerContentTapped — side-tap navigation is paged-mode-only.
// - Custom TapZoneConfig mappings are honored (matches the legacy
//   TapZoneDispatcher contract).
//
// @coordinates-with: ReaderTapZoneRouter.swift, TapZoneConfig.swift,
//                    ReaderNotifications.swift, EPUBLayoutPreference.swift

import XCTest
import Foundation
import UIKit
@testable import Shpindle

@MainActor
final class ReaderTapZoneRouterTests: XCTestCase {

    // MARK: - Pure dispatch (no notification side effects)

    func test_paged_leftZone_resolvesToPreviousPage() {
        let action = ReaderTapZoneRouter.action(
            x: 50, totalWidth: 1000, layout: .paged
        )
        XCTAssertEqual(action, .previousPage)
    }

    func test_paged_centerZone_resolvesToToggleChrome() {
        let action = ReaderTapZoneRouter.action(
            x: 500, totalWidth: 1000, layout: .paged
        )
        XCTAssertEqual(action, .toggleChrome)
    }

    func test_paged_rightZone_resolvesToNextPage() {
        let action = ReaderTapZoneRouter.action(
            x: 900, totalWidth: 1000, layout: .paged
        )
        XCTAssertEqual(action, .nextPage)
    }

    func test_scroll_leftZone_resolvesToToggleChrome_notPreviousPage() {
        let action = ReaderTapZoneRouter.action(
            x: 50, totalWidth: 1000, layout: .scroll
        )
        XCTAssertEqual(action, .toggleChrome)
    }

    func test_scroll_rightZone_resolvesToToggleChrome_notNextPage() {
        let action = ReaderTapZoneRouter.action(
            x: 900, totalWidth: 1000, layout: .scroll
        )
        XCTAssertEqual(action, .toggleChrome)
    }

    func test_nilLayout_anyZone_resolvesToToggleChrome() {
        XCTAssertEqual(
            ReaderTapZoneRouter.action(x: 50, totalWidth: 1000, layout: nil),
            .toggleChrome
        )
        XCTAssertEqual(
            ReaderTapZoneRouter.action(x: 500, totalWidth: 1000, layout: nil),
            .toggleChrome
        )
        XCTAssertEqual(
            ReaderTapZoneRouter.action(x: 900, totalWidth: 1000, layout: nil),
            .toggleChrome
        )
    }

    // MARK: - Edge cases

    func test_paged_zeroWidth_resolvesToCenter() {
        // Defensive — degenerate width falls through to .center per TapZoneConfig.
        let action = ReaderTapZoneRouter.action(
            x: 0, totalWidth: 0, layout: .paged
        )
        XCTAssertEqual(action, .toggleChrome)
    }

    func test_paged_negativeX_resolvesToPreviousPage() {
        let action = ReaderTapZoneRouter.action(
            x: -10, totalWidth: 1000, layout: .paged
        )
        XCTAssertEqual(action, .previousPage)
    }

    func test_paged_xExceedsWidth_resolvesToNextPage() {
        let action = ReaderTapZoneRouter.action(
            x: 1500, totalWidth: 1000, layout: .paged
        )
        XCTAssertEqual(action, .nextPage)
    }

    // MARK: - Custom config

    func test_paged_customConfig_isHonored() {
        let config = TapZoneConfig(
            leftAction: .toggleChrome,
            centerAction: .none,
            rightAction: .previousPage
        )
        XCTAssertEqual(
            ReaderTapZoneRouter.action(x: 50, totalWidth: 1000, layout: .paged, config: config),
            .toggleChrome
        )
        XCTAssertEqual(
            ReaderTapZoneRouter.action(x: 500, totalWidth: 1000, layout: .paged, config: config),
            .none
        )
        XCTAssertEqual(
            ReaderTapZoneRouter.action(x: 900, totalWidth: 1000, layout: .paged, config: config),
            .previousPage
        )
    }

    func test_scroll_customConfig_stillCollapsesToToggleChrome() {
        // The layout gate must take precedence over the custom mapping —
        // scroll mode never produces page-turn notifications.
        let config = TapZoneConfig(
            leftAction: .nextPage,
            centerAction: .previousPage,
            rightAction: .nextPage
        )
        XCTAssertEqual(
            ReaderTapZoneRouter.action(x: 50, totalWidth: 1000, layout: .scroll, config: config),
            .toggleChrome
        )
        XCTAssertEqual(
            ReaderTapZoneRouter.action(x: 500, totalWidth: 1000, layout: .scroll, config: config),
            .toggleChrome
        )
    }

    // MARK: - dispatch posts the correct notification

    func test_dispatch_pagedLeft_postsReaderPreviousPage() {
        let exp = expectation(description: "readerPreviousPage posted")
        nonisolated(unsafe) var posted = false
        let token = NotificationCenter.default.addObserver(
            forName: .readerPreviousPage, object: nil, queue: .main
        ) { _ in
            posted = true
            exp.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        ReaderTapZoneRouter.dispatch(x: 50, totalWidth: 1000, layout: .paged)

        wait(for: [exp], timeout: 1.0)
        XCTAssertTrue(posted)
    }

    func test_dispatch_pagedRight_postsReaderNextPage() {
        let exp = expectation(description: "readerNextPage posted")
        let token = NotificationCenter.default.addObserver(
            forName: .readerNextPage, object: nil, queue: .main
        ) { _ in
            exp.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        ReaderTapZoneRouter.dispatch(x: 900, totalWidth: 1000, layout: .paged)

        wait(for: [exp], timeout: 1.0)
    }

    func test_dispatch_pagedCenter_postsReaderContentTapped() {
        let exp = expectation(description: "readerContentTapped posted")
        let token = NotificationCenter.default.addObserver(
            forName: .readerContentTapped, object: nil, queue: .main
        ) { _ in
            exp.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        ReaderTapZoneRouter.dispatch(x: 500, totalWidth: 1000, layout: .paged)

        wait(for: [exp], timeout: 1.0)
    }

    func test_dispatch_scrollLeft_postsReaderContentTapped_notPreviousPage() {
        let exp = expectation(description: "readerContentTapped posted")
        nonisolated(unsafe) var previousPagePosted = false
        let contentToken = NotificationCenter.default.addObserver(
            forName: .readerContentTapped, object: nil, queue: .main
        ) { _ in exp.fulfill() }
        let prevToken = NotificationCenter.default.addObserver(
            forName: .readerPreviousPage, object: nil, queue: .main
        ) { _ in previousPagePosted = true }
        defer {
            NotificationCenter.default.removeObserver(contentToken)
            NotificationCenter.default.removeObserver(prevToken)
        }

        ReaderTapZoneRouter.dispatch(x: 50, totalWidth: 1000, layout: .scroll)

        wait(for: [exp], timeout: 1.0)
        XCTAssertFalse(previousPagePosted,
            ".readerPreviousPage MUST NOT fire in scroll layout")
    }

    func test_dispatch_nilLayout_postsReaderContentTapped() {
        let exp = expectation(description: "readerContentTapped posted")
        let token = NotificationCenter.default.addObserver(
            forName: .readerContentTapped, object: nil, queue: .main
        ) { _ in
            exp.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(token) }

        ReaderTapZoneRouter.dispatch(x: 900, totalWidth: 1000, layout: nil)

        wait(for: [exp], timeout: 1.0)
    }

    // MARK: - .none action posts nothing (legacy contract from TapZoneDispatcher)

    func test_dispatch_pagedWithNoneAction_postsNothing() {
        let config = TapZoneConfig(
            leftAction: .none, centerAction: .none, rightAction: .none
        )
        nonisolated(unsafe) var fired = false
        let names: [Notification.Name] = [
            .readerNextPage, .readerPreviousPage, .readerContentTapped
        ]
        let tokens = names.map { name in
            NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: .main
            ) { _ in fired = true }
        }
        defer { tokens.forEach { NotificationCenter.default.removeObserver($0) } }

        ReaderTapZoneRouter.dispatch(x: 50, totalWidth: 1000, layout: .paged, config: config)
        ReaderTapZoneRouter.dispatch(x: 500, totalWidth: 1000, layout: .paged, config: config)
        ReaderTapZoneRouter.dispatch(x: 900, totalWidth: 1000, layout: .paged, config: config)

        // Spin briefly so any erroneously-posted notifications drain.
        let drain = expectation(description: "drain runloop")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { drain.fulfill() }
        wait(for: [drain], timeout: 0.5)

        XCTAssertFalse(fired,
            "no notification should fire when all zones map to .none")
    }

    // MARK: - Bug #338: selection-popover tap suppression

    func test_dispatch_suppressedWhileSelectionPopoverVisible() {
        ReaderTapZoneRouter.selectionPopoverVisible = true
        defer {
            ReaderTapZoneRouter.selectionPopoverVisible = false
            ReaderTapZoneRouter.dismissGraceDeadline = .distantPast
        }
        nonisolated(unsafe) var fired = false
        let tokens = [Notification.Name.readerNextPage, .readerPreviousPage, .readerContentTapped].map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main) { _ in fired = true }
        }
        defer { tokens.forEach { NotificationCenter.default.removeObserver($0) } }

        ReaderTapZoneRouter.dispatch(x: 900, totalWidth: 1000, layout: .paged)

        let drain = expectation(description: "drain")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { drain.fulfill() }
        wait(for: [drain], timeout: 0.5)
        XCTAssertFalse(fired, "a tap while the selection popover is up must not page-turn or toggle chrome")
    }

    func test_dispatch_suppressedDuringDismissGrace_thenResumes() {
        ReaderTapZoneRouter.selectionPopoverVisible = false
        ReaderTapZoneRouter.dismissGraceDeadline = Date().addingTimeInterval(60)
        defer { ReaderTapZoneRouter.dismissGraceDeadline = .distantPast }
        XCTAssertTrue(ReaderTapZoneRouter.isSuppressed(),
            "inside the one-shot grace, the dismissing tap is swallowed")

        ReaderTapZoneRouter.dismissGraceDeadline = Date().addingTimeInterval(-1)
        XCTAssertFalse(ReaderTapZoneRouter.isSuppressed(),
            "past the deadline, tap grammar resumes")
    }
}

// Task 0244: edge strip (grip rejection).
@MainActor
final class ReaderTapZoneRouterEdgeTests: XCTestCase {
    private var realState: (@MainActor () -> UIApplication.State)!

    override func setUp() async throws {
        realState = ReaderTapZoneRouter.appState
        ReaderTapZoneRouter.appState = { .active }
    }

    override func tearDown() async throws {
        ReaderTapZoneRouter.appState = realState
    }

    func test_deadEdge_boundaries() {
        let w: CGFloat = 400
        XCTAssertEqual(ReaderTapZoneRouter.deadEdge(x: 0, totalWidth: w), .left)
        XCTAssertEqual(ReaderTapZoneRouter.deadEdge(x: 9.9, totalWidth: w), .left)
        XCTAssertNil(ReaderTapZoneRouter.deadEdge(x: 10, totalWidth: w))
        XCTAssertNil(ReaderTapZoneRouter.deadEdge(x: 200, totalWidth: w))
        XCTAssertNil(ReaderTapZoneRouter.deadEdge(x: 390, totalWidth: w))
        XCTAssertEqual(ReaderTapZoneRouter.deadEdge(x: 390.1, totalWidth: w), .right)
        XCTAssertEqual(ReaderTapZoneRouter.deadEdge(x: 400, totalWidth: w), .right)
        XCTAssertNil(ReaderTapZoneRouter.deadEdge(x: 5, totalWidth: 0))
    }

    func test_swallowedTap_logsTapIgnored_andOutsideTapDoesNot() {
        var lines: [String] = []
        PositionTrace.sink = { lines.append($0) }
        defer { PositionTrace.sink = nil }
        XCTAssertTrue(ReaderTapZoneRouter.swallowsTap(x: 2, y: 100, totalWidth: 400, totalHeight: 800))
        XCTAssertEqual(lines, ["tap-ignored edge=left x=0.005 y=0.125"])
        lines.removeAll()
        XCTAssertTrue(ReaderTapZoneRouter.swallowsTap(x: 399, y: 800, totalWidth: 400, totalHeight: 800))
        XCTAssertTrue(lines.first?.hasPrefix("tap-ignored edge=right") == true)
        lines.removeAll()
        XCTAssertFalse(ReaderTapZoneRouter.swallowsTap(x: 30, y: 100, totalWidth: 400, totalHeight: 800))
        XCTAssertTrue(lines.isEmpty)
    }

    func test_edgeTapPostsNothing_swipeUnaffected() {
        // The swallow decision is made before dispatch, so a swallowed tap never reaches the
        // notification posts; swipes never go through the tap router at all.
        let posted = expectation(description: "no turn")
        posted.isInverted = true
        let t = NotificationCenter.default.addObserver(forName: .readerPreviousPage, object: nil, queue: nil) { _ in posted.fulfill() }
        defer { NotificationCenter.default.removeObserver(t) }
        if !ReaderTapZoneRouter.swallowsTap(x: 0, y: 10, totalWidth: 400, totalHeight: 800) {
            ReaderTapZoneRouter.dispatch(x: 0, totalWidth: 400, layout: .paged)
        }
        wait(for: [posted], timeout: 0.2)
    }
}

// Task 0250: a touch delivered after the app resigned active (lock, home swipe, a system
// panel) is not a page turn.
@MainActor
final class ReaderTapZoneRouterInactiveTests: XCTestCase {
    private var realState: (@MainActor () -> UIApplication.State)!
    private var lines: [String] = []

    override func setUp() async throws {
        realState = ReaderTapZoneRouter.appState
        PositionTrace.sink = { [unowned self] in lines.append($0) }
    }

    override func tearDown() async throws {
        ReaderTapZoneRouter.appState = realState
        PositionTrace.sink = nil
    }

    /// What the bridges do with a tap; returns the notifications it posted.
    private func tap(x: CGFloat) -> [Notification.Name] {
        nonisolated(unsafe) var posted: [Notification.Name] = []
        let tokens = [Notification.Name.readerNextPage, .readerPreviousPage, .readerContentTapped].map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: nil) { posted.append($0.name) }
        }
        defer { tokens.forEach(NotificationCenter.default.removeObserver) }
        if !ReaderTapZoneRouter.swallowsTap(x: x, y: 600, totalWidth: 400, totalHeight: 800) {
            ReaderTapZoneRouter.dispatch(x: x, totalWidth: 400, layout: .paged)
        }
        return posted
    }

    func test_active_tapsTurnAndToggle() {
        ReaderTapZoneRouter.appState = { .active }
        XCTAssertEqual(tap(x: 14), [.readerPreviousPage])
        XCTAssertEqual(tap(x: 200), [.readerContentTapped])
        XCTAssertEqual(tap(x: 380), [.readerNextPage])
        XCTAssertFalse(lines.contains { $0.hasPrefix("tap-ignored") })
    }

    func test_inactiveOrBackground_noTurnNoChromeToggle_andLogged() {
        for state in [UIApplication.State.inactive, .background] {
            ReaderTapZoneRouter.appState = { state }
            for x: CGFloat in [14, 200, 380] {
                lines.removeAll()
                XCTAssertEqual(tap(x: x), [], "x=\(x)")
                XCTAssertEqual(lines, [String(format: "tap-ignored reason=inactive x=%.3f y=0.750", x / 400)])
            }
        }
    }

    func test_backToActive_tapsTurnAgain() {
        ReaderTapZoneRouter.appState = { .inactive }
        XCTAssertEqual(tap(x: 380), [])
        ReaderTapZoneRouter.appState = { .active }
        XCTAssertEqual(tap(x: 380), [.readerNextPage])
    }
}
