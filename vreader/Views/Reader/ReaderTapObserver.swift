// Purpose: Recognizes reader taps from Readium's pointer stream (task 0049).
//
// Key decisions:
// - Replaces Readium's `.activate` observer, which expects every `down` to be
//   followed by `up` or `cancel`. Readium's script drops any pointer event over
//   a decoration, so a touch that starts on plain text and lifts over a
//   highlight never ends, and `.activate` then ignores every later tap.
// - The newest `down` therefore replaces any pointer still open. The one cost:
//   two fingers tapping without moving count as one tap.
// - A tap WebKit gave to a link does nothing else (task 0060). Readium drops
//   pointer events that start on a link, but WebKit also gives a link the click
//   of a finger that lands just beside it, and those events do arrive here.
//
// @coordinates-with: ReadiumReaderCoordinator+ImageViewer.swift

#if canImport(UIKit)
import Foundation
import ReadiumNavigator

/// The tap state machine, apart from `PointerEvent` (which tests cannot build).
struct ReaderTapRecognizer {
    /// How far a finger may drift from where it landed and still be tapping.
    private static let slop: CGFloat = 10

    private var pending: (id: AnyHashable, location: CGPoint)?

    /// Whether this event completes a tap.
    mutating func receive(_ phase: PointerEvent.Phase, id: AnyHashable, at location: CGPoint) -> Bool {
        switch phase {
        case .down:
            pending = (id, location)
        case .move:
            // A drag, or a second finger on the move.
            if let start = pending,
               start.id != id
                || hypot(location.x - start.location.x, location.y - start.location.y) > Self.slop {
                pending = nil
            }
        case .up:
            guard pending?.id == id else { return false }
            pending = nil
            return true
        case .cancel:
            if pending?.id == id { pending = nil }
        }
        return false
    }
}

/// Whether a link took the touch behind a tap (task 0060).
struct ReaderLinkTapGuard {
    /// The link delegate can run shortly before the touch's `down` reaches the
    /// observer, so an activation this much earlier still belongs to it.
    static let lead: Duration = .milliseconds(500)
    /// How long a tap beside a link waits for the link to be activated.
    static let grace: Duration = .milliseconds(350)
    /// How far from a link, in points, WebKit may still give it a finger's click.
    static let reach: CGFloat = 30

    /// Whether a link is within `reach` of `point`. A reflowable page fills the
    /// navigator from its top left, so the two share coordinates.
    static func nearLinkScript(at point: CGPoint) -> String {
        """
        (function(x,y,d){return Array.prototype.some.call(document.querySelectorAll('a[href]'),function(a){
        return Array.prototype.some.call(a.getClientRects(),function(r){
        return x>r.left-d&&x<r.right+d&&y>r.top-d&&y<r.bottom+d;});});})(\(point.x),\(point.y),\(reach))
        """
    }

    private var activatedAt: ContinuousClock.Instant?

    mutating func linkActivated(at instant: ContinuousClock.Instant = .now) {
        activatedAt = instant
    }

    func claims(tapBegunAt begun: ContinuousClock.Instant) -> Bool {
        activatedAt.map { $0 >= begun - Self.lead } ?? false
    }
}

@MainActor
final class ReaderTapObserver: InputObserving {
    private var recognizer = ReaderTapRecognizer()
    private var begunAt = ContinuousClock.now
    private let onTap: @MainActor (PointerEvent, ContinuousClock.Instant) async -> Bool

    init(onTap: @escaping @MainActor (PointerEvent, ContinuousClock.Instant) async -> Bool) {
        self.onTap = onTap
    }

    func didReceive(_ event: PointerEvent) async -> Bool {
        // As `.activate`: touches and plain main-button clicks only.
        if case let .mouse(mouse) = event.pointer, mouse.buttons != [], mouse.buttons != .main {
            return false
        }
        // A modified `down` starts nothing.
        if event.phase == .down, !event.modifiers.isEmpty {
            recognizer = ReaderTapRecognizer()
            return false
        }
        if event.phase == .down { begunAt = .now }
        guard recognizer.receive(event.phase, id: event.pointer.id, at: event.location) else {
            return false
        }
        return await onTap(event, begunAt)
    }

    func didReceive(_ event: KeyEvent) async -> Bool { false }
}
#endif
