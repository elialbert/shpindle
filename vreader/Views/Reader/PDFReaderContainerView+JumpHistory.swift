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
        didSet { persister?.historyChanged(history) }
    }
    @ObservationIgnored private var persister: ReaderJumpHistoryPersister<Int>?

    var canGoBack: Bool { !history.back.isEmpty }
    var canGoForward: Bool { !history.forward.isEmpty }

    /// Installs a book's saved history; from then on every change is saved.
    func install(
        _ record: ReaderJumpHistoryRecord?, key: String, openingAt page: Int?,
        store: ReaderJumpHistoryStore = .shared
    ) {
        persister = nil
        history = ReaderJumpHistoryPersister<Int>.restored(record, openingAt: page) { Int($0) }
        let persister = ReaderJumpHistoryPersister<Int>(
            key: key, store: store, history: history, encode: { String($0) })
        if let page { persister.noteLocation(page) }
        persister.flush()
        self.persister = persister
    }

    /// A jump from `origin` to `target`. Every PDF source but read aloud and
    /// restore records (a PDF has no chapters, so a scrubber release is a jump).
    func recordJump(from origin: Int, to target: Int, source: ReaderJumpSource) {
        guard source.recordsHistory, origin != target else { return }
        history.recordJump(from: origin)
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

#if canImport(UIKit)
extension PDFReaderContainerView {
    /// Loads the book's history once the open restore has placed the page.
    func installJumpHistory(openingAt page: Int) async {
        let key = viewModel.bookFingerprintKey
        let record = await ReaderJumpHistoryStore.shared.load(key: key)
        jumpHistory.install(record, key: key, openingAt: page)
    }

    /// Every PDF jump goes through here so it is recorded.
    func jump(toPage page: Int, source: ReaderJumpSource) {
        jumpHistory.recordJump(from: viewModel.currentPageIndex, to: page, source: source)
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
