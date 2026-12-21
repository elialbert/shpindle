// Purpose: Task 0247 — a book opened from an Updates note link is a visit: the reader looks at the
// teammate's note without its saved place moving. While a reader is visiting, its position is not
// saved (so not synced), it records no reading session, and its jump history is not written.
// "Back to Updates" closes the book and asks the library to reopen the sheet at the same row;
// closing the book any other way also ends the visit. Turning a few pages away from the note, or
// leaving its chapter, makes the visit reading: from then on the reader saves as usual.
//
// Key decisions:
// - One visit at a time (one reader is open). It starts when the reader takes the link
//   (`TeammateAnnotationLinkOpener`); a link still waiting to be taken already counts, so a reader
//   that opens for it starts visiting before its first position report.
// - Readers copy "visiting" into their own state when they open and on `.start`, and clear it
//   only on `.promoted`. The end of a visit (back, close) never makes a closing reader save: its
//   copy stays set until it is gone, whatever order the disappear callbacks run in.
// - Pure bookkeeping here (no UI, no storage): the readers act on `.readerVisitDidChange`.
// - Telemetry: the `UpdateCenter` log's deep-link line gains `visit=start|back|close|promoted`;
//   PositionTrace gets `snap ev=visit-start` (on landing) and `snap ev=visit-end` with the place
//   saved before the visit (the place the next open lands on), and tags lines `visit=1`.
//
// @coordinates-with: TeammateAnnotationLinkOpener.swift, TeammateAnnotationLink.swift,
//   ReadiumEPUBHost+Body.swift, PDFReaderContainerView.swift, ReaderContainerView+ReadingSessions.swift,
//   LibraryView.swift

import Foundation
import Observation

extension Notification.Name {
    /// `object` is the book's fingerprint key (String); `userInfo["event"]` a `ReaderVisit.Event` raw value.
    static let readerVisitDidChange = Notification.Name("shpindle.readerVisitDidChange")
}

@MainActor @Observable
final class ReaderVisit {
    static let shared = ReaderVisit()
    /// Page turns away from the note that make a visit reading (owner may change it).
    static let promoteAfterTurns = 3

    enum Event: String { case start, back, close, promoted }

    struct Active: Equatable {
        let bookKey: String
        var annotationId: String
        /// The Updates row the note was opened from, for Back to Updates.
        var entryId: UUID?
        /// Where the note is; nil when its place is unknown.
        var anchor: Locator?
        /// Turns count only once the reader is on the note.
        var landed = false
        /// The place last counted.
        var lastPlace: Locator?
        var turns = 0
        /// Back to Updates was tapped; the reader is closing.
        var leavingForUpdates = false
    }

    struct ReopenRequest: Equatable { let entryId: UUID? }

    private(set) var active: Active?
    /// Set by Back to Updates; the library takes it when the reader is gone.
    @ObservationIgnored private(set) var reopenRequest: ReopenRequest?
    /// The place saved before the visit, for the PositionTrace lines (set by the reader, which
    /// may learn it before or after the visit starts).
    @ObservationIgnored private var savedSpot: (book: String, spot: PositionTrace.Spot?)?

    @ObservationIgnored private let links: TeammateAnnotationLinkCenter
    @ObservationIgnored private let notifications: NotificationCenter

    init(links: TeammateAnnotationLinkCenter = .shared, notifications: NotificationCenter = .default) {
        self.links = links
        self.notifications = notifications
    }

    /// Whether a reader of this book is visiting now: a visit of it is on, or an Updates link
    /// for it waits for its reader.
    func isVisiting(_ bookKey: String) -> Bool {
        isActive(bookKey) || links.hasPending(forBook: bookKey)
    }

    /// A visit of this book is on (the reader took its link).
    func isActive(_ bookKey: String) -> Bool { active?.bookKey == bookKey }

    /// Whether the Back to Updates pill shows for this book.
    func showsBackPill(_ bookKey: String) -> Bool {
        guard let active, active.bookKey == bookKey else { return false }
        return !active.leavingForUpdates
    }

    // MARK: - Lifecycle

    /// The reader took an Updates link. A second link while visiting the same book moves the
    /// visit to that note (turns count again from it).
    func start(_ link: TeammateAnnotationLink) {
        if var current = active, current.bookKey == link.fingerprintKey {
            current.annotationId = link.annotationId
            current.entryId = link.entryId ?? current.entryId
            current.anchor = link.locator
            current.landed = false
            current.lastPlace = nil
            current.turns = 0
            current.leavingForUpdates = false
            active = current
            log(.start, current)
            return
        }
        // One reader is open at a time; a leftover visit of another book is over.
        if let other = active { finish(other, .close) }
        let visit = Active(
            bookKey: link.fingerprintKey, annotationId: link.annotationId, entryId: link.entryId,
            anchor: link.locator)
        active = visit
        reopenRequest = nil
        if savedSpot?.book != visit.bookKey { savedSpot = nil }
        log(.start, visit)
        notifications.post(name: .readerVisitDidChange, object: visit.bookKey,
                           userInfo: ["event": Event.start.rawValue])
    }

    /// The reader saved before the visit at `spot` (the place the next open lands on).
    func noteSavedPlace(_ spot: PositionTrace.Spot?, forBook bookKey: String) {
        guard isVisiting(bookKey) else { return }
        savedSpot = (bookKey, spot)
    }

    /// The reader is on the note (or stopped trying to get there): page turns count from `place`.
    func landed(at place: Locator?, forBook bookKey: String) {
        guard var visit = active, visit.bookKey == bookKey, !visit.landed else { return }
        visit.landed = true
        visit.lastPlace = place
        active = visit
        PositionTrace.emit(PositionTrace.snapshotLine(
            event: "visit-start", book: bookKey, spot: spot(forBook: bookKey), visit: true))
    }

    /// A position the reader reported. Returns true when it made the visit reading: it left the
    /// note's EPUB chapter, or it is the `promoteAfterTurns`th page turn since landing (a PDF has
    /// no chapters: every page change is a turn).
    @discardableResult
    func notePosition(_ locator: Locator, forBook bookKey: String) -> Bool {
        guard var visit = active, visit.bookKey == bookKey, visit.landed, !visit.leavingForUpdates else { return false }
        if let reference = visit.anchor ?? visit.lastPlace, Self.leftChapter(locator, reference) {
            finish(visit, .promoted)
            return true
        }
        if let last = visit.lastPlace, Self.samePage(last, locator) { return false }
        visit.lastPlace = locator
        visit.turns += 1
        guard visit.turns >= Self.promoteAfterTurns else {
            active = visit
            return false
        }
        finish(visit, .promoted)
        return true
    }

    /// Back to Updates: the reader is about to close; the library reopens the sheet at the row.
    func backToUpdates(forBook bookKey: String) {
        guard var visit = active, visit.bookKey == bookKey else { return }
        visit.leavingForUpdates = true
        active = visit
        reopenRequest = ReopenRequest(entryId: visit.entryId)
    }

    /// The reader of this book went away: its visit, if any, is over.
    func readerClosed(forBook bookKey: String) {
        guard let visit = active, visit.bookKey == bookKey else { return }
        finish(visit, visit.leavingForUpdates ? .back : .close)
    }

    /// The pending reopen of the Updates sheet, removed.
    func takeReopenRequest() -> ReopenRequest? {
        defer { reopenRequest = nil }
        return reopenRequest
    }

    private func finish(_ visit: Active, _ event: Event) {
        active = nil
        log(event, visit)
        PositionTrace.emit(PositionTrace.snapshotLine(
            event: "visit-end", book: visit.bookKey, spot: spot(forBook: visit.bookKey), visit: false)
            + " end=\(event.rawValue) turns=\(visit.turns)")
        savedSpot = nil
        notifications.post(name: .readerVisitDidChange, object: visit.bookKey,
                           userInfo: ["event": event.rawValue])
    }

    private func spot(forBook bookKey: String) -> PositionTrace.Spot {
        (savedSpot?.book == bookKey ? savedSpot?.spot : nil) ?? PositionTrace.Spot()
    }

    private func log(_ event: Event, _ visit: Active) {
        TeammateAnnotationLinkCenter.logger.info(
            "deep link book=\(visit.bookKey, privacy: .public) annotation=\(visit.annotationId, privacy: .public) visit=\(event.rawValue, privacy: .public) turns=\(visit.turns)")
    }

    // MARK: - Places

    /// An EPUB place in another chapter than `reference`. Never for a PDF page (PR #256 review:
    /// a PDF page change is a turn, not leaving a chapter).
    nonisolated static func leftChapter(_ place: Locator, _ reference: Locator) -> Bool {
        guard place.page == nil, reference.page == nil else { return false }
        return !sameChapter(place, reference)
    }

    /// Same chapter (EPUB) or same page (PDF).
    nonisolated static func sameChapter(_ a: Locator, _ b: Locator) -> Bool {
        if a.page != nil || b.page != nil { return a.page == b.page }
        guard let x = a.href.map(TeammateAnnotationLinkOpener.chapterPath),
              let y = b.href.map(TeammateAnnotationLinkOpener.chapterPath) else { return false }
        return x == y || x.hasSuffix("/" + y) || y.hasSuffix("/" + x)
    }

    /// The same page: same chapter and progression (a re-report or relayout of it).
    nonisolated static func samePage(_ a: Locator, _ b: Locator) -> Bool {
        guard sameChapter(a, b) else { return false }
        if a.page != nil { return true }
        guard let p = a.progression, let q = b.progression else { return a.progression == b.progression }
        return abs(p - q) < 0.0005
    }
}

extension Notification {
    /// The `ReaderVisit.Event` a `.readerVisitDidChange` carries.
    var readerVisitEvent: ReaderVisit.Event? {
        (userInfo?["event"] as? String).flatMap(ReaderVisit.Event.init(rawValue:))
    }
}
