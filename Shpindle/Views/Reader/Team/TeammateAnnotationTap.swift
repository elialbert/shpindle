// Purpose: Tap plumbing for teammate annotations (task 0099): the event and its
// notification. Own-vs-teammate arbitration happens in the decoration styles
// (see ReadiumDecorationHighlightAdapter+Teammates.swift), not here.

import Foundation
import CoreGraphics

extension Notification.Name {
    /// `object` is a `TeammateAnnotationTapEvent`.
    static let teammateAnnotationTapped = Notification.Name("shpindle.teammateAnnotationTapped")
}

struct TeammateAnnotationTapEvent: Sendable, Equatable {
    let annotationId: String
    let sourceRect: CGRect
}

import SwiftUI

/// Feeds the reader's renderer with the teammate annotations to draw, re-evaluated
/// when the poll lands or the "Show teammate presence" setting changes, and shows
/// the read-only card on a tap.
struct TeammateAnnotationsPainter: ViewModifier {
    let controller: TeamPresenceController
    /// Task 0157: the reader theme's `supportsLowLight`, for the card sheet.
    var isLowLight = false
    let apply: ([TeammateAnnotationDisplay]) -> Void
    /// Task 0164: where the Highlights list reads the same rows from.
    var feed: TeammateAnnotationFeed = .shared
    @AppStorage(TeamPresenceController.enabledKey) private var enabled = true

    func body(content: Content) -> some View {
        content
            .onChange(of: displays, initial: true) { _, items in
                apply(items)
                feed.publish(items, owner: ObjectIdentifier(controller))
            }
            .onDisappear { feed.clear(owner: ObjectIdentifier(controller)) }
            .teammateAnnotationCardPresenter(controller: controller, isLowLight: isLowLight)
            .annotationOverlapPresenter(controller: controller, isLowLight: isLowLight)
    }

    private var displays: [TeammateAnnotationDisplay] {
        enabled ? controller.annotationDisplays() : []
    }
}
