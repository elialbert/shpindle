// Purpose: Side-tap → page-turn dispatcher for the native reader bridges.
//
// Background: Bug #239 (regression of features #21 / #25). Feature #54 WI-3
// (commit e30f769) deleted `ReaderUnifiedDispatch.swift`, the only mount of
// the legacy `.tapZoneOverlay(config:)` modifier. `TapZoneDispatcher` had been
// the sole producer of `.readerNextPage` / `.readerPreviousPage` app-wide; once
// it was unmounted, every native reader container's `onReceive(.readerNextPage)`
// observer went dead and side-tap page-turn stopped working in Paged layout
// across all five native readers (TXT / MD / EPUB / AZW3 / PDF).
//
// This file restores the producer — without re-introducing the deleted SwiftUI
// overlay, which used to swallow scroll gestures on UIKit-backed renderers
// (bug #70). Instead, each native bridge already owns its own tap handler;
// `ReaderTapZoneRouter` is the small pure helper they call to translate a tap
// at (x, totalWidth) into a `.readerNextPage` / `.readerPreviousPage` /
// `.readerContentTapped` notification — the very notifications the containers
// already observe.
//
// Design source: dev-docs/designs/shpindle-fidelity-v1/project/design-notes/reader-navigation.md
// §1 (30/40/30 zone grammar carried over from `shpindle-reader.jsx::handleTap`)
// and §2.2 (side-tap in paged mode). The Swift `TapZoneConfig.zone(atX:totalWidth:)`
// helper that this router delegates to splits the screen into thirds — kept as
// the canonical zone classifier rather than re-imposing 30/40/30 to avoid
// breaking the existing `TapZoneTests` table; the difference is one-pixel-class
// at the boundaries and the bug #239 user-visible repro is satisfied by either
// split.
//
// Key decisions:
// - Layout-gated: ONLY in `.paged` layout do the left/right zones produce
//   page-turn notifications. In `.scroll` (and `nil`) every tap collapses to
//   `.readerContentTapped` — the legacy chrome-toggle behavior. This matches
//   the reader-navigation design (paged mode = discrete-page grammar; scroll
//   mode = continuous flow, no chapter walls).
// - Action lookup honors a caller-supplied `TapZoneConfig` (defaults to the
//   feature-#25 default mapping: left=prev, center=toggle, right=next), so the
//   legacy customization contract is preserved.
// - Pure `action(...)` separated from the side-effecting `dispatch(...)` so
//   unit tests can exercise the routing decision without a notification
//   round-trip (the dispatch overload covers the wiring path).
//
// - Task 0250: the bridges ask `swallowsTap` right before dispatching, after any
//   await, so a tap delivered once the app is no longer active does nothing. Only
//   taps: swipes, keys, VoiceOver and programmatic moves never go through it.
//
// @coordinates-with: TapZoneConfig.swift, ReaderNotifications.swift,
//                    EPUBLayoutPreference.swift, TapZoneOverlay.swift
//                    (kept dormant for legacy compat — its TapZoneDispatcher
//                    contract is what this router reproduces; the modifier
//                    itself is never re-mounted on native readers).

import Foundation
import SwiftUI
import UIKit

/// Pure helper + dispatcher that turns a tap at (x, totalWidth) into a
/// `TapAction` and, optionally, the matching `NotificationCenter` post.
///
/// Native reader bridges (TXT / MD / EPUB / AZW3 / PDF) call `dispatch(...)`
/// from their existing UIKit tap handler / WKWebView JS bridge after the
/// per-bridge pre-checks (highlight hit-test, link clicks, link-suppress
/// regions, etc.) have not claimed the tap.
enum ReaderTapZoneRouter {

    /// Bug #338 (Codex round-2): while the selection popover is up, the
    /// outside tap that dismisses it must act as a PURE dismissal — it must
    /// not also page-turn (navigating away from the just-selected text) or
    /// toggle chrome. The presenter raises this while its card is visible and
    /// arms a short one-shot grace on dismissal, because the bridges' tap
    /// reports arrive asynchronously (JS bridge / navigator delegate) AFTER
    /// the SwiftUI gesture that closed the card.
    @MainActor static var selectionPopoverVisible = false
    /// Task 0014: while the highlight action card / sheet is presented,
    /// reader tap-grammar must be suppressed so neither tapping the highlight
    /// nor tapping outside to dismiss the card turns the page or toggles chrome.
    @MainActor static var highlightPopoverVisible = false
    /// One-shot grace deadline: taps reported before this instant are
    /// swallowed (the dismissing tap itself, or a tap racing decoration
    /// activation). Set by presenters at dismissal / activation; never
    /// shortened below an already-active deadline.
    @MainActor static var dismissGraceDeadline: Date = .distantPast

    /// True when reader tap-grammar should be suppressed (selection popover or
    /// highlight card up, or inside the dismissal grace window).
    @MainActor static func isSuppressed(now: Date = Date()) -> Bool {
        selectionPopoverVisible || highlightPopoverVisible || now < dismissGraceDeadline
    }

    /// Arms (or extends) the one-shot tap-suppression grace window without
    /// shortening an already-longer active grace window.
    @MainActor static func armDismissGrace(duration: TimeInterval = 0.45, now: Date = Date()) {
        let candidate = now.addingTimeInterval(duration)
        if candidate > dismissGraceDeadline {
            dismissGraceDeadline = candidate
        }
    }

    /// Task 0244: a tap whose touch point is closer than this (pt) to the left or right edge of
    /// the surface is a gripping thumb or palm, not a page turn. One place to tune it.
    static let edgeDeadZone: CGFloat = 10

    enum Edge: String, Equatable { case left, right }

    /// The edge a tap at `x` falls in (strictly inside `edgeDeadZone` of it), nil elsewhere.
    static func deadEdge(x: CGFloat, totalWidth: CGFloat) -> Edge? {
        guard x.isFinite, totalWidth.isFinite, totalWidth > 0 else { return nil }
        if x < edgeDeadZone { return .left }
        if x > totalWidth - edgeDeadZone { return .right }
        return nil
    }

    /// Task 0250: the one read of the app's state for taps (tests replace it). A touch
    /// can be delivered after the app resigned active (lock, home swipe, a system panel);
    /// acting on it moves the saved place as the user leaves.
    @MainActor static var appState: @MainActor () -> UIApplication.State = {
        UIApplication.shared.applicationState
    }

    #if DEBUG
    /// Task 0250, UI tests: XCUITest cannot touch an app that really is inactive (the
    /// system panel takes the touch), so with this argument taps see `.inactive` until
    /// the app has been to the background once, then the real state.
    static let inactiveUntilBackgroundedArgument = "--taps-inactive-until-backgrounded"

    @MainActor
    static func installInactiveTapHook(arguments: [String]) {
        guard arguments.contains(inactiveUntilBackgroundedArgument) else { return }
        let real = appState
        appState = { .inactive }
        _ = NotificationCenter.default.addMainActorObserver(
            forName: UIApplication.didEnterBackgroundNotification
        ) { appState = real }
    }
    #endif

    /// True (and logs `tap-ignored`) when the tap must do nothing: the app is not active,
    /// or the tap is in an edge strip. Ask at the moment the tap would act.
    /// `x`/`y` are in the surface's coordinates; `totalHeight` scales the logged y.
    @MainActor
    static func swallowsTap(x: CGFloat, y: CGFloat, totalWidth: CGFloat, totalHeight: CGFloat) -> Bool {
        let why: PositionTrace.TapIgnoredReason
        if appState() != .active {
            why = .inactive
        } else if let edge = deadEdge(x: x, totalWidth: totalWidth) {
            why = .edge(edge.rawValue)
        } else {
            return false
        }
        PositionTrace.noteTapIgnored(
            why, x: totalWidth > 0 ? Double(x / totalWidth) : 0,
            y: totalHeight > 0 ? Double(y / totalHeight) : 0)
        return true
    }

    /// As above for a tap at `point` in `view`'s coordinates, measured against the WINDOW's
    /// edges (the reader view can sit inside horizontal safe areas in landscape).
    @MainActor
    static func swallowsTap(at point: CGPoint, in view: UIView) -> Bool {
        guard let window = view.window else {
            return swallowsTap(
                x: point.x - view.bounds.minX, y: point.y - view.bounds.minY,
                totalWidth: view.bounds.width, totalHeight: view.bounds.height)
        }
        let inWindow = view.convert(point, to: window)
        return swallowsTap(
            x: inWindow.x - window.bounds.minX, y: inWindow.y - window.bounds.minY,
            totalWidth: window.bounds.width, totalHeight: window.bounds.height)
    }

    /// Resolves a tap at `x` on a surface of width `totalWidth` to a
    /// `TapAction`, gated by the layout preference.
    ///
    /// - In `.paged` layout, the zone the tap falls in (per
    ///   `TapZoneConfig.zone(atX:totalWidth:)`) maps to the action defined
    ///   by `config` — by default left → previousPage, center → toggleChrome,
    ///   right → nextPage.
    /// - In `.scroll` layout (or when `layout` is nil), every tap returns
    ///   `.toggleChrome`. Page-turn is paged-mode-only.
    static func action(
        x: CGFloat,
        totalWidth: CGFloat,
        layout: EPUBLayoutPreference?,
        config: TapZoneConfig = .default
    ) -> TapAction {
        guard layout == .paged else { return .toggleChrome }
        let zone = TapZoneConfig.zone(atX: x, totalWidth: totalWidth)
        return config.action(for: zone)
    }

    /// Dispatches the resolved action over `NotificationCenter`, posting one
    /// of:
    /// - `.readerNextPage` — paged-mode right-zone tap.
    /// - `.readerPreviousPage` — paged-mode left-zone tap.
    /// - `.readerContentTapped` — center-zone tap, or any tap outside paged
    ///   layout. Native reader containers observe this notification to toggle
    ///   their chrome.
    /// - nothing — when the resolved action is `.none` (legacy feature-#25
    ///   configurability allows a user to deliberately mute a zone).
    ///
    /// Same notification contract as the legacy `TapZoneDispatcher.dispatch`.
    @MainActor
    static func dispatch(
        x: CGFloat,
        totalWidth: CGFloat,
        layout: EPUBLayoutPreference?,
        config: TapZoneConfig = .default,
        readerToken: UUID? = nil
    ) {
        dispatch(action(x: x, totalWidth: totalWidth, layout: layout, config: config), readerToken: readerToken)
    }

    @MainActor
    static func dismissVisibleChrome(isDrawModeActive: Bool, isChromeVisible: Bool) -> Bool {
        guard InkDrawModeGestureGate.allowsOverlayDismiss(
            isDrawModeActive: isDrawModeActive, isChromeVisible: isChromeVisible
        ) else { return false }
        dispatch(.toggleChrome)
        return true
    }

    /// `readerToken`: the posting reader's (Task 0180), carried on a content tap.
    @MainActor
    static func dispatch(_ resolved: TapAction, readerToken: UUID? = nil) {
        // Bug #338 (Codex round-2): a tap while the selection popover is up —
        // or within the one-shot grace after its dismissal — is the popover's
        // dismissal gesture, not reader navigation. Swallow it.
        guard !isSuppressed() else { return }
        switch resolved {
        case .previousPage:
            PositionTrace.noteTap(forward: false)
            NotificationCenter.default.post(name: .readerPreviousPage, object: nil)
        case .nextPage:
            PositionTrace.noteTap(forward: true)
            NotificationCenter.default.post(name: .readerNextPage, object: nil)
        case .toggleChrome:
            NotificationCenter.default.post(
                name: .readerContentTapped, object: nil, userInfo: ReaderEventSource.userInfo(readerToken))
        case .none:
            break
        }
    }
}
