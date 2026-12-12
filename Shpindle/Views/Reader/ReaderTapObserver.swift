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
    /// observer (about 40 ms seen), so an activation this much earlier still
    /// belongs to it.
    static let lead: Duration = .milliseconds(200)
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

/// The links of one loaded chapter, so that a tap can be judged without asking
/// the page. The rects are in the web view's scroll-content coordinates, which
/// a page turn within the chapter does not move.
struct ReaderLinkRects {
    /// `[scrollX, scrollY, left, top, right, bottom, …]`, the rects as the
    /// viewport sees them, or null for a chapter with too many to keep.
    static let script = """
    (function(){var out=[window.scrollX,window.scrollY],links=document.querySelectorAll('a[href]');
    for(var i=0;i<links.length;i++){var rects=links[i].getClientRects();
    for(var j=0;j<rects.length;j++){var r=rects[j];out.push(r.left,r.top,r.right,r.bottom);
    if(out.length>8000){return null;}}}return out;})()
    """

    private weak var page: AnyObject?
    private let size: CGSize
    private let contentSize: CGSize
    private let rects: [CGRect]

    /// Nil unless the page's scroll position is the scroll view's `offset`:
    /// otherwise the two do not share coordinates (right-to-left, mid-scroll).
    init?(scriptResult: Any?, page: AnyObject, size: CGSize, contentSize: CGSize, offset: CGPoint) {
        guard let values = scriptResult as? [Double], values.count >= 2, (values.count - 2) % 4 == 0,
              abs(values[0] - offset.x) <= 1, abs(values[1] - offset.y) <= 1 else { return nil }
        self.page = page
        self.size = size
        self.contentSize = contentSize
        rects = stride(from: 2, to: values.count, by: 4).map {
            CGRect(x: values[$0] + values[0], y: values[$0 + 1] + values[1],
                   width: values[$0 + 2] - values[$0], height: values[$0 + 3] - values[$0 + 1])
        }
    }

    /// Whether the rects were measured on this page as it is now laid out.
    func describes(_ page: AnyObject, size: CGSize, contentSize: CGSize) -> Bool {
        self.page === page && self.size == size && self.contentSize == contentSize
    }

    /// `point` is in scroll-content coordinates.
    func isNearLink(_ point: CGPoint) -> Bool {
        rects.contains { $0.insetBy(dx: -ReaderLinkTapGuard.reach, dy: -ReaderLinkTapGuard.reach).contains(point) }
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
