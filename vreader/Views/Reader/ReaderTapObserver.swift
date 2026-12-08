// Purpose: Recognizes reader taps from Readium's pointer stream (task 0049).
//
// Key decisions:
// - Replaces Readium's `.activate` observer, which expects every `down` to be
//   followed by `up` or `cancel`. Readium's script drops any pointer event over
//   a decoration, so a touch that starts on plain text and lifts over a
//   highlight never ends, and `.activate` then ignores every later tap.
// - The newest `down` therefore replaces any pointer still open. The one cost:
//   two fingers tapping without moving count as one tap.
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

@MainActor
final class ReaderTapObserver: InputObserving {
    private var recognizer = ReaderTapRecognizer()
    private let onTap: @MainActor (PointerEvent) -> Bool

    init(onTap: @escaping @MainActor (PointerEvent) -> Bool) {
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
        guard recognizer.receive(event.phase, id: event.pointer.id, at: event.location) else {
            return false
        }
        return onTap(event)
    }

    func didReceive(_ event: KeyEvent) async -> Bool { false }
}
#endif
