// Purpose: Task 0164 — hands the teammate annotations the open reader is drawing
// to the Highlights list. The reader host owns the `TeamPresenceController`; the
// list is presented from the container above it, so it reads from here.
//
// An owner token keeps a reader that is going away from clearing what a newly
// opened reader just published (close and reopen race).
//
// @coordinates-with: TeammateAnnotationTap.swift, HighlightsSheet.swift

import Foundation
import Observation

@MainActor
@Observable
final class TeammateAnnotationFeed {
    static let shared = TeammateAnnotationFeed()

    /// Already filtered by the "Show teammate presence" setting.
    private(set) var displays: [TeammateAnnotationDisplay] = []
    @ObservationIgnored private var owner: ObjectIdentifier?

    init() {}

    func publish(_ items: [TeammateAnnotationDisplay], owner: ObjectIdentifier) {
        self.owner = owner
        if displays != items { displays = items }
    }

    /// Only the reader that published last can clear.
    func clear(owner: ObjectIdentifier) {
        guard self.owner == owner else { return }
        self.owner = nil
        displays = []
    }
}
