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
//   signal (a short or single-position EPUB). `ReadingEndDetector` decides once
//   per reading; the store only ever moves none/want/reading to finished.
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

    /// Where the book's last page starts, from its page map (Readium positions or PDF pages).
    private(set) var lastPageStart: Double?
    private var origin: Double?
    private var departed = false
    private var armed = true
    private var firedAt: Double?
    private var current: Double?

    /// The progression that counts as the end: 98%, or the last page's start if earlier.
    var effectiveThreshold: Double {
        guard let lastPageStart, lastPageStart > 0 else { return Self.threshold }
        return min(Self.threshold, lastPageStart)
    }

    /// The reader's page map. Print page labels are skipped: the last labelled
    /// page may be followed by unnumbered back matter.
    func pageMapChanged(_ map: ReaderPageMap?) {
        guard let map, !map.usesPrintLabels, let last = map.entries.last?.fraction, last.isFinite else { return }
        lastPageStart = last
    }

    /// A new place in the book. True when this is the end and the book should be finished.
    func positionChanged(_ progression: Double?) -> Bool {
        let place = (progression?.isFinite == true ? progression : nil) ?? 0
        current = place
        if origin == nil { origin = place }
        if let origin, abs(place - origin) > Self.moved { departed = true }
        if let firedAt, place < firedAt - Self.moved {
            self.firedAt = nil
            armed = true
        }
        // A one-page book (a one-page PDF) is at its end wherever it is.
        let onlyPage = lastPageStart == 0
        return consider(atEnd: onlyPage || place >= effectiveThreshold - 1e-9)
    }

    /// The reader says the screen on show is the book's last.
    func endScreenReached() -> Bool {
        consider(atEnd: true)
    }

    private func consider(atEnd: Bool) -> Bool {
        guard atEnd, armed else { return false }
        // Still where the book opened (not at its start): not reached, just resumed.
        if !departed, let origin, origin > 0.01 { return false }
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

    /// Queued behind the first-open write; never replaces a status the user chose.
    private func finishBook() {
        guard let recorder else { return }
        let key = fingerprintKey
        Task { await recorder.finishAtEnd(fingerprintKey: key) }
    }

    func body(content: Content) -> some View {
        content
            .onAppear {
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
            .onDisappear { recorder?.readerClosed(token: token) }
            .onReceive(NotificationCenter.default.publisher(for: .readerPositionDidChange)) { notification in
                // The bus is app-wide: a replaced reader's late relocation names another book.
                guard notification.readerToken == token, let locator = notification.object as? Locator,
                      locator.bookFingerprint.canonicalKey == fingerprintKey else { return }
                recorder?.readerPosition(totalProgression: locator.totalProgression, page: locator.page, token: token)
                if detector.positionChanged(locator.totalProgression) { finishBook() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .readerReachedEnd)) { notification in
                guard notification.readerToken == token else { return }
                if detector.endScreenReached() { finishBook() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .readerPageMapDidChange)) { notification in
                guard notification.readerToken == token else { return }
                detector.pageMapChanged(notification.object as? ReaderPageMap)
            }
            .onReceive(NotificationCenter.default.publisher(for: .readerContentTapped)) { notification in
                guard notification.readerToken == token else { return }
                recorder?.readerActivity(token: token)
            }
            .onChange(of: isSpeaking) { _, speaking in
                recorder?.readAloudChanged(active: speaking, token: token)
            }
    }
}
