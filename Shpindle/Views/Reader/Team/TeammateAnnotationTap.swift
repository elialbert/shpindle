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

/// What the reader's renderer draws for teammates: their annotations, and (task
/// 0227) you, for the badge your replies add at a teammate's highlight.
struct TeammateRenderSet: Equatable {
    let displays: [TeammateAnnotationDisplay]
    let me: TeamMember?
}

/// Feeds the reader's renderer with the teammate annotations to draw, re-evaluated
/// when the poll lands or the "Show teammate presence" setting changes, and opens
/// the thread sheet on a tap (task 0227).
struct TeammateAnnotationsPainter: ViewModifier {
    let controller: TeamPresenceController
    /// Task 0227: the book the thread sheet's replies are saved to.
    let bookKey: String
    /// Task 0157: the reader theme's `supportsLowLight`, for the card sheet.
    var isLowLight = false
    /// Task 0227: PDF only, the drawn rects of a teammate's highlight for a reply's anchor.
    var pdfAnchor: @MainActor (String) -> AnnotationAnchor? = { _ in nil }
    let apply: (TeammateRenderSet) -> Void
    /// Task 0164: where the Highlights list reads the same rows from.
    var feed: TeammateAnnotationFeed = .shared
    @AppStorage(TeamPresenceController.enabledKey) private var enabled = true

    func body(content: Content) -> some View {
        content
            .onChange(of: renderSet, initial: true) { _, set in
                apply(set)
                feed.publish(set.displays, owner: ObjectIdentifier(controller))
            }
            .onDisappear { feed.clear(owner: ObjectIdentifier(controller)) }
            .annotationThreadPresenter(
                controller: controller, bookKey: bookKey, isLowLight: isLowLight, pdfAnchor: pdfAnchor)
            .annotationOverlapPresenter(controller: controller, isLowLight: isLowLight)
            .teammateAnnotationLinkOpener(controller: controller, bookKey: bookKey)
    }

    private var renderSet: TeammateRenderSet {
        TeammateRenderSet(displays: enabled ? controller.annotationDisplays() : [], me: controller.me)
    }
}
