// Purpose: Task 0245 — the deep link from an Updates row to one teammate annotation: open the
// book at that annotation and present its note card (the sheet a tap on the highlight opens).
//
// Key decisions:
// - The link is a pending slot plus a notification, so it works for a cold reader (the reader
//   consumes the slot when it appears) and for a book already open (the notification wakes it).
// - A link is taken once (`take`) and only by the reader of the same book, so a stale link
//   never opens in another book or after the reader closed and reopened.
//
// @coordinates-with: UpdateCenterView.swift, LibraryView.swift, TeammateAnnotationLinkOpener.swift

import Foundation
import OSLog

extension Notification.Name {
    /// Posted when a link is requested; `object` is the book's fingerprint key (String).
    static let teammateAnnotationLinkRequested = Notification.Name("shpindle.teammateAnnotationLinkRequested")
}

struct TeammateAnnotationLink: Sendable {
    let fingerprintKey: String
    let annotationId: String
    /// Where the annotation sits; nil when the row's coordinates cannot be placed.
    let locator: Locator?
    let requestedAt: Date
    /// Task 0247: the Updates row the note was tapped in, for Back to Updates.
    let entryId: UUID?

    /// Builds the link for a stored teammate note. The locator is the one the Annotations sheet's
    /// jump uses for a teammate's annotation.
    init(fingerprintKey: String, note: TeammateAnnotation, entryId: UUID? = nil, requestedAt: Date = Date()) {
        self.fingerprintKey = fingerprintKey
        self.annotationId = note.id
        self.requestedAt = requestedAt
        self.entryId = entryId
        self.locator = DocumentFingerprint(canonicalKey: fingerprintKey).flatMap {
            Locator.validated(
                bookFingerprint: $0, href: note.href, progression: note.progression,
                totalProgression: note.totalProgression, page: note.page,
                textQuote: note.quote.isEmpty ? nil : note.quote,
                textContextBefore: note.textBefore, textContextAfter: note.textAfter)
        }
    }
}

@MainActor
final class TeammateAnnotationLinkCenter {
    static let shared = TeammateAnnotationLinkCenter()
    /// A link nobody took in this long is dropped (the reader never opened).
    static let lifetime: TimeInterval = 30

    private(set) var pending: TeammateAnnotationLink?

    func request(_ link: TeammateAnnotationLink) {
        pending = link
        NotificationCenter.default.post(name: .teammateAnnotationLinkRequested, object: link.fingerprintKey)
    }

    /// The pending link for this book, removed from the slot. A link for another book stays.
    func take(forBook key: String, now: Date = Date()) -> TeammateAnnotationLink? {
        guard let link = pending else { return nil }
        if now.timeIntervalSince(link.requestedAt) > Self.lifetime { pending = nil; return nil }
        guard link.fingerprintKey == key else { return nil }
        pending = nil
        return link
    }

    /// Task 0247: an unexpired link for this book waits to be taken (not removed).
    func hasPending(forBook key: String, now: Date = Date()) -> Bool {
        guard let link = pending, link.fingerprintKey == key else { return false }
        return now.timeIntervalSince(link.requestedAt) <= Self.lifetime
    }

    func clear() { pending = nil }

    static let logger = TailLogger(subsystem: "com.elialbert.shpindle", category: "UpdateCenter")
}
