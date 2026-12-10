// Purpose: Tap plumbing for teammate annotations (task 0099): the event, its
// notification, and a "the user's own highlight was just tapped" clock so an
// overlapped tap opens the user's own menu and not the teammate card.

import Foundation
import CoreGraphics

extension Notification.Name {
    /// `object` is a `TeammateAnnotationTapEvent`.
    static let teammateAnnotationTapped = Notification.Name("vreader.teammateAnnotationTapped")
}

struct TeammateAnnotationTapEvent: Sendable, Equatable {
    let annotationId: String
    let sourceRect: CGRect
}

@MainActor
enum OwnHighlightTapRecency {
    private static var lastTap: Date?
    static let window: TimeInterval = 0.6

    static func noteTap(now: Date = Date()) { lastTap = now }

    static func tappedRecently(now: Date = Date()) -> Bool {
        guard let lastTap else { return false }
        return now.timeIntervalSince(lastTap) < window
    }

    static func reset() { lastTap = nil }
}

import SwiftUI

/// Feeds the reader's renderer with the teammate annotations to draw, re-evaluated
/// when the poll lands or the "Show teammate presence" setting changes, and shows
/// the read-only card on a tap.
struct TeammateAnnotationsPainter: ViewModifier {
    let controller: TeamPresenceController
    let apply: ([TeammateAnnotationDisplay]) -> Void
    @AppStorage(TeamPresenceController.enabledKey) private var enabled = true

    func body(content: Content) -> some View {
        content
            .onChange(of: displays, initial: true) { _, items in apply(items) }
            .teammateAnnotationCardPresenter(controller: controller)
    }

    private var displays: [TeammateAnnotationDisplay] {
        enabled ? controller.annotationDisplays() : []
    }
}
