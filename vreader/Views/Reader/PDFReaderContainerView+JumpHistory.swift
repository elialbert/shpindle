// Purpose: Task 0159 — Back/Forward history for the PDF reader, the same model
// as EPUB (`ReaderJumpHistory`) over page indexes. Search results, highlights,
// notes, bookmarks, contents, Go to page and the scrubber all record; page
// turns and scrolling do not. Saved per book like the EPUB history.
//
// @coordinates-with: ReaderJumpHistory.swift, PDFReaderContainerView.swift,
//   PDFReaderContainerView+Overlays.swift

import Foundation
import Observation

@MainActor @Observable
final class PDFJumpHistory: ReaderHistoryNavigating {
    private(set) var history = ReaderJumpHistory<Int>() {
        didSet {
            persister?.historyChanged(history)
            changes += 1
        }
    }
    @ObservationIgnored private var persister: ReaderJumpHistoryPersister<Int>?
    /// Counts history changes, so the open can tell the reader jumped meanwhile.
    @ObservationIgnored private(set) var changes = 0
    /// Bumped when an open starts and when the reader closes: an open installs
    /// only if no bump happened in between (a closed reader never saves).
    @ObservationIgnored private var session = 0
    /// Jumps made before the opening place was known leave from it; the first
    /// one's target is held until `install` knows that place.
    @ObservationIgnored private var openingJumpTarget: Int?
    @ObservationIgnored private var lastEarlyTarget: Int?

    var canGoBack: Bool { !history.back.isEmpty }
    var canGoForward: Bool { !history.forward.isEmpty }

    func beginSession() -> Int {
        session += 1
        return session
    }

    func endSession() {
        session += 1
        persister = nil
    }

    /// Installs a book's saved history; from then on every change is saved.
    /// `openingAt` is the saved page (read with `openedFromSync`, one row);
    /// `location` is where the reader is now (`last`). Jumps made before are
    /// kept on top of the saved stacks; one made before the opening place was
    /// known leaves from `openingAt`. Skipped if `session` is stale.
    func install(
        _ record: ReaderJumpHistoryRecord?, key: String, openingAt page: Int?, openedFromSync: Bool,
        location: Int? = nil, session: Int? = nil, store: ReaderJumpHistoryStore = .shared
    ) {
        if let session, session != self.session { return }
        let early = history
        persister = nil
        var restored = ReaderJumpHistoryPersister<Int>.restored(
            record, openingAt: page, openedFromSync: openedFromSync) { Int($0) }
        if let target = openingJumpTarget, let page, page != target {
            restored.recordJump(from: page)
        }
        openingJumpTarget = nil
        lastEarlyTarget = nil
        if !early.isEmpty {
            early.back.forEach { restored.recordJump(from: $0) }
            restored = ReaderJumpHistory(back: restored.back, forward: early.forward)
        }
        history = restored
        let persister = ReaderJumpHistoryPersister<Int>(
            key: key, store: store, history: history, encode: { String($0) })
        if let place = location ?? page { persister.noteLocation(place) }
        persister.flush()
        self.persister = persister
    }

    /// A jump from `origin` to `target`. Every PDF source but read aloud and
    /// restore records (a PDF has no chapters, so a scrubber release is a jump).
    /// A nil origin means the opening place, not known yet (the page is still
    /// covered while the saved position loads).
    func recordJump(from origin: Int?, to target: Int, source: ReaderJumpSource) {
        guard source.recordsHistory else { return }
        guard let from = origin ?? lastEarlyTarget else {
            openingJumpTarget = target
            lastEarlyTarget = target
            return
        }
        if origin == nil { lastEarlyTarget = target }
        guard from != target else { return }
        history.recordJump(from: from)
    }

    /// The page to go to, or nil. Entries at `origin` or past the last page
    /// are dropped.
    func move(_ direction: ReadiumHistoryDirection, from origin: Int, pageCount: Int) -> Int? {
        var next = history
        while let target = next.pop(direction) {
            guard target != origin, (0..<pageCount).contains(target) else { continue }
            next.recordDeparture(from: origin, moving: direction)
            history = next
            return target
        }
        history = next
        return nil
    }

    func noteLocation(_ page: Int) { persister?.noteLocation(page) }

    func flush() { persister?.flush() }
}

/// Task 0159: notices PDFKit following an internal link. The link is found
/// when the touch begins (before PDFKit can move the page), and recorded when
/// the page actually changes shortly after, from the link's page to the page
/// PDFKit went to.
struct PDFLinkTracker {
    static let window: TimeInterval = 1.0
    private var touched: (fromPage: Int, at: TimeInterval)?
    private var followed = false

    mutating func linkTouched(onPage page: Int, at time: TimeInterval) {
        touched = (page, time)
        followed = false
    }

    /// The followed link, if this page change is the first one right after a
    /// link touch.
    mutating func pageChanged(to page: Int, at time: TimeInterval) -> PDFLinkJump? {
        guard let touched, !followed, time - touched.at <= Self.window,
              page != touched.fromPage else { return nil }
        followed = true
        return PDFLinkJump(fromPage: touched.fromPage, toPage: page)
    }

    /// A tap that touched a link does not also toggle the chrome.
    func suppressesTap(at time: TimeInterval) -> Bool {
        guard let touched else { return false }
        return time - touched.at <= Self.window
    }
}

/// Task 0159: an internal PDF link PDFKit followed by itself.
struct PDFLinkJump: Sendable, Equatable {
    let fromPage: Int
    let toPage: Int
}

#if canImport(UIKit)
extension PDFReaderContainerView {
    /// The book's saved history, and its saved position with that
    /// position's provenance (one read, so they belong together).
    nonisolated static func loadJumpHistory(
        key: String, persistence: PersistenceActor?
    ) async -> (ReaderJumpHistoryRecord?, PersistenceActor.SavedPositionSnapshot) {
        async let saved = (try? await persistence?.savedPositionSnapshot(bookFingerprintKey: key))
            ?? PersistenceActor.SavedPositionSnapshot()
        let record = await ReaderJumpHistoryStore.shared.load(key: key)
        return (record, await saved)
    }

    func recordLinkFollowed(_ note: Notification) {
        guard let link = note.object as? PDFLinkJump else { return }
        jumpHistory.recordJump(from: link.fromPage, to: link.toPage, source: .link)
    }

    /// Every PDF jump goes through here so it is recorded. While the page is
    /// still covered (the saved position loading) the reader is not anywhere
    /// yet: the jump leaves from the opening place, settled at install.
    func jump(toPage page: Int, source: ReaderJumpSource) {
        let origin = savedHighlightRecords == nil ? nil : viewModel.currentPageIndex
        jumpHistory.recordJump(from: origin, to: page, source: source)
        restoredPage = PDFPageRequest(page: page)
        viewModel.pageDidChange(to: page)
    }

    func moveInHistory(_ direction: ReadiumHistoryDirection) {
        guard let page = jumpHistory.move(
            direction, from: viewModel.currentPageIndex, pageCount: viewModel.totalPages) else { return }
        restoredPage = PDFPageRequest(page: page)
        viewModel.pageDidChange(to: page)
    }
}
#endif
