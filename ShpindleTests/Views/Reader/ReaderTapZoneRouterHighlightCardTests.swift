// Purpose: Task 0014 — Swift Testing unit tests verifying that
// `ReaderTapZoneRouter` suppresses page turns and chrome toggles while the
// highlight action card is visible and during its dismissal grace window.
//
// @coordinates-with: ReaderTapZoneRouter.swift, HighlightPopoverModifierBody.swift,
//   ReadiumDecorationHighlightAdapter.swift

import Testing
import Foundation
@testable import Shpindle

@Suite("ReaderTapZoneRouter — highlight card tap suppression", .serialized)
@MainActor
struct ReaderTapZoneRouterHighlightCardTests {

    private func resetRouterState() {
        ReaderTapZoneRouter.selectionPopoverVisible = false
        ReaderTapZoneRouter.highlightPopoverVisible = false
        ReaderTapZoneRouter.dismissGraceDeadline = .distantPast
    }

    @Test("isSuppressed is true while highlightPopoverVisible is true")
    func suppressedWhileHighlightCardVisible() {
        resetRouterState()
        defer { resetRouterState() }

        #expect(!ReaderTapZoneRouter.isSuppressed())
        ReaderTapZoneRouter.highlightPopoverVisible = true
        #expect(ReaderTapZoneRouter.isSuppressed())
    }

    @Test("dispatch posts no page-turn or chrome notification across all zones while highlight card is up")
    func dispatchSuppressedAcrossAllZonesWhileHighlightCardVisible() {
        resetRouterState()
        defer { resetRouterState() }

        ReaderTapZoneRouter.highlightPopoverVisible = true

        nonisolated(unsafe) var received: [Notification.Name] = []
        let names: [Notification.Name] = [.readerPreviousPage, .readerContentTapped, .readerNextPage]
        let tokens = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                received.append(name)
            }
        }
        defer { tokens.forEach { NotificationCenter.default.removeObserver($0) } }

        // Left, centre, and right zones in paged mode.
        ReaderTapZoneRouter.dispatch(x: 50, totalWidth: 1000, layout: .paged)
        ReaderTapZoneRouter.dispatch(x: 500, totalWidth: 1000, layout: .paged)
        ReaderTapZoneRouter.dispatch(x: 950, totalWidth: 1000, layout: .paged)

        #expect(received.isEmpty)
    }

    @Test("armDismissGrace suppresses taps until the deadline passes and never shortens an active window")
    func armDismissGraceBehavior() {
        resetRouterState()
        defer { resetRouterState() }

        let now = Date(timeIntervalSince1970: 1_000)
        ReaderTapZoneRouter.armDismissGrace(duration: 0.45, now: now)
        #expect(ReaderTapZoneRouter.isSuppressed(now: now.addingTimeInterval(0.20)))
        #expect(!ReaderTapZoneRouter.isSuppressed(now: now.addingTimeInterval(0.50)))

        // A shorter grace armed while a longer one is active must not shorten it.
        ReaderTapZoneRouter.armDismissGrace(duration: 1.0, now: now)
        ReaderTapZoneRouter.armDismissGrace(duration: 0.1, now: now)
        #expect(ReaderTapZoneRouter.isSuppressed(now: now.addingTimeInterval(0.8)))
    }

    @Test("dispatch resumes normal left/centre/right routing once highlight card is dismissed and grace expires")
    func dispatchResumesAfterCardDismissAndGraceExpiry() {
        resetRouterState()
        defer { resetRouterState() }

        ReaderTapZoneRouter.highlightPopoverVisible = true
        ReaderTapZoneRouter.highlightPopoverVisible = false
        ReaderTapZoneRouter.dismissGraceDeadline = Date().addingTimeInterval(-1)

        nonisolated(unsafe) var received: [Notification.Name] = []
        let names: [Notification.Name] = [.readerPreviousPage, .readerContentTapped, .readerNextPage]
        let tokens = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                received.append(name)
            }
        }
        defer { tokens.forEach { NotificationCenter.default.removeObserver($0) } }

        ReaderTapZoneRouter.dispatch(x: 50, totalWidth: 1000, layout: .paged)
        ReaderTapZoneRouter.dispatch(x: 500, totalWidth: 1000, layout: .paged)
        ReaderTapZoneRouter.dispatch(x: 950, totalWidth: 1000, layout: .paged)

        #expect(received == [.readerPreviousPage, .readerContentTapped, .readerNextPage])
    }
}
