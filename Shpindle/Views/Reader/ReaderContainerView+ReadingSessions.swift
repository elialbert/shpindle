// Purpose: Task 0180/0197 — the reader's side of reading sessions and status:
// feeds the session recorder (open, page turns, taps, read-aloud, leave) and
// marks the book finished when the reader reaches its end (no prompt).
//
// Key decisions:
// - Positions, page maps, end signals and taps count only when they carry this
//   reader's token (its readers put it in `userInfo`): the bus is app-wide.
// - Every hook only hands a timestamp or a progression to the recorder; nothing
//   here waits on storage, so page turns and opens are untouched.
// - "The end" is ~98%, the start of the book's last page when that comes earlier
//   (progressions are where a page starts), or the reader's own "last screen"
//   signal (a short or single-position EPUB); a PDF ends on its last page, exactly. `ReadingEndDetector` decides once
//   per reading; the store only ever moves none/want/reading to finished.
// - Task 0247: a book visited from an Updates note is not reading: no session, no
//   first-open status, no finish at the end. A visit that becomes reading opens the
//   session then; a visit starting in the open book closes the one in progress.
//
// @coordinates-with: ReaderContainerView.swift, ReadingSessionRecorder.swift,
//   ReadingStatsStore.swift, ReadiumReaderCoordinator+EndOfBook.swift

import SwiftUI

/// Decides when the reader has reached the end of the book, once per reading.
///
/// - A place counts as the end at `effectiveThreshold`, or when the reader says
///   the screen on show is the last (`endScreenReached`).
/// - Where the book was opened does not count: reopening on the last page of a
///   book the user set back to "reading" must not finish it again. Only a place
///   the reader moved to counts, except for a book opened at its very start (a
///   one-screen book has nowhere to move to).
/// - After it fires it fires again only once the reader has moved back from the end.
@MainActor
final class ReadingEndDetector {
    static let threshold = 0.98
    /// How far a place must differ from another to count as moved.
    static let moved = 0.02
    /// How far a place must differ from where the book opened to count as a real page turn
    /// (smaller than `moved`: one page of a long book, above a relayout's jitter).
    static let turned = 0.005
    /// Any forward move this large is a real page turn (a book resumed at 99.7% has under 0.5% left).
    static let forward = 0.0001

    /// Where an EPUB's last Readium position starts (nil with fewer than two positions:
    /// a single-position book says nothing about its screens).
    private(set) var lastPageStart: Double?
    /// A PDF's page count (from its page map); PDFs end on the last page, not at 98%.
    private(set) var pdfPageCount: Int?
    private var origin: Double?
    private var departed = false
    private var armed = true
    private var firedAt: Double?
    private var current: Double?
    private var currentPage: Int?

    /// The progression that counts as the end of an EPUB: 98%, or the last position's start if earlier.
    var effectiveThreshold: Double {
        guard let lastPageStart, lastPageStart > 0 else { return Self.threshold }
        return min(Self.threshold, lastPageStart)
    }

    /// The reader's page map. EPUB print page labels are skipped: the last labelled
    /// page may be followed by unnumbered back matter. True when the new map puts the
    /// place already on show at the end (a one-page PDF whose map arrives after its position).
    func pageMapChanged(_ map: ReaderPageMap?, isPDF: Bool) -> Bool {
        guard let map else { return false }
        if isPDF {
            pdfPageCount = map.count > 0 ? map.count : nil
        } else {
            guard !map.usesPrintLabels, map.count > 1, let last = map.entries.last?.fraction, last.isFinite else { return false }
            lastPageStart = last
        }
        guard current != nil else { return false }
        return consider(atEnd: isAtEnd(place: current ?? 0, page: currentPage))
    }

    /// A new place in the book (`page` is a PDF's 0-based page). True when this is the end
    /// and the book should be finished.
    func positionChanged(_ progression: Double?, page: Int? = nil) -> Bool {
        let place = (progression?.isFinite == true ? progression : nil) ?? 0
        current = place
        currentPage = page
        if origin == nil { origin = place; originPage = page }
        if let originPage, let page {
            if page != originPage { departed = true }
        } else if let origin, abs(place - origin) > Self.turned || place - origin > Self.forward { departed = true }
        if let firedAt, place < firedAt - Self.moved {
            self.firedAt = nil
            armed = true
        }
        return consider(atEnd: isAtEnd(place: place, page: page))
    }

    private var originPage: Int?

    private func isAtEnd(place: Double, page: Int?) -> Bool {
        if let pdfPageCount {
            guard let page else { return false }
            return page + 1 >= pdfPageCount
        }
        return place >= effectiveThreshold - 1e-9
    }

    /// The reader says the screen on show is the book's last.
    func endScreenReached() -> Bool {
        endScreenChecked(isLast: true)
    }

    /// The reader checked the screen on show (only in the last chapter). The first
    /// check says whether the book opened on its end screen: if not, reaching the end
    /// screen later is a real arrival even when progression barely moved (a book
    /// resumed at 99.7%). If it opened on the end screen, only moving away counts.
    func endScreenChecked(isLast: Bool) -> Bool {
        if originScreenWasEnd == nil { originScreenWasEnd = isLast && !departed }
        guard isLast else { return false }
        return consider(atEnd: true, arrived: originScreenWasEnd == false)
    }
    private var originScreenWasEnd: Bool?

    private func consider(atEnd: Bool, arrived: Bool = false) -> Bool {
        guard atEnd, armed else { return false }
        // Still where the book opened (not at its start): not reached, just resumed.
        if !departed, !arrived, let origin, origin > 0.01 { return false }
        armed = false
        firedAt = current
        return true
    }
}

/// Feeds the recorder from the reader. A modifier so `ReaderContainerView.body`
/// stays inside the type-checker budget.
struct ReadingSessionTracking: ViewModifier {
    let fingerprintKey: String
    let format: String
    let isSpeaking: Bool
    let detector: ReadingEndDetector
    /// Where the reader already is when the session opens (a position posted
    /// before `onAppear` would otherwise be missed).
    let currentLocator: Locator?
    /// This reader instance (`ReaderContainerView.readerToken`). Its readers put
    /// it on every position, page map and tap they post, so a replaced reader's
    /// late event (even for the same book) is not taken for this one's.
    let token: UUID
    @Environment(\.readingSessions) private var recorder
    /// Task 0247: this reader is visiting from an Updates note.
    @State private var visiting = false

    /// Queued behind the first-open write; never replaces a status the user chose.
    private func finishBook() {
        guard let recorder else { return }
        let key = fingerprintKey
        Task { await recorder.finishAtEnd(fingerprintKey: key) }
    }

    /// The session starts where the reader is.
    private func openSession() {
        recorder?.readerOpened(
            fingerprintKey: fingerprintKey,
            hasRealPages: BookFormat(rawValue: format.lowercased()) == .pdf,
            token: token
        )
        if let locator = currentLocator, locator.bookFingerprint.canonicalKey == fingerprintKey {
            recorder?.readerPosition(totalProgression: locator.totalProgression, page: locator.page, token: token)
        }
        recorder?.readAloudChanged(active: isSpeaking, token: token)
    }

    func body(content: Content) -> some View {
        content
            .onAppear {
                visiting = ReaderVisit.shared.isVisiting(fingerprintKey)
                if !visiting { openSession() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .readerVisitDidChange)) { notification in
                guard notification.object as? String == fingerprintKey else { return }
                switch notification.readerVisitEvent {
                case .start where !visiting:
                    visiting = true
                    recorder?.readerClosed(token: token)
                case .promoted where visiting:
                    visiting = false
                    openSession()
                default:
                    break
                }
            }
            .onDisappear { recorder?.readerClosed(token: token) }
            .onReceive(NotificationCenter.default.publisher(for: .readerPositionDidChange)) { notification in
                // The bus is app-wide: a replaced reader's late relocation names another book.
                guard !visiting, notification.readerToken == token, let locator = notification.object as? Locator,
                      locator.bookFingerprint.canonicalKey == fingerprintKey else { return }
                recorder?.readerPosition(totalProgression: locator.totalProgression, page: locator.page, token: token)
                if detector.positionChanged(locator.totalProgression, page: locator.page) { finishBook() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .readerReachedEnd)) { notification in
                guard !visiting, notification.readerToken == token else { return }
                let isLast = (notification.userInfo?[ReaderEventSource.isLastScreenKey] as? Bool) ?? true
                if detector.endScreenChecked(isLast: isLast) { finishBook() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .readerPageMapDidChange)) { notification in
                guard notification.readerToken == token else { return }
                let isPDF = BookFormat(rawValue: format.lowercased()) == .pdf
                if detector.pageMapChanged(notification.object as? ReaderPageMap, isPDF: isPDF), !visiting { finishBook() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .readerContentTapped)) { notification in
                guard !visiting, notification.readerToken == token else { return }
                recorder?.readerActivity(token: token)
            }
            .onChange(of: isSpeaking) { _, speaking in
                recorder?.readAloudChanged(active: speaking, token: token)
            }
    }
}
