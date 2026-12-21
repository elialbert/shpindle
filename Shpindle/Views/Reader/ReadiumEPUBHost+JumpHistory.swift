// Purpose: Task 0159 — loads and saves the EPUB reader's Back/Forward history
// per book. Loaded on open (instead of starting empty), saved on every change,
// and the reader's place saved on leaving the book or going to the background,
// so a reopen somewhere else (another device moved the position) is one Back
// away from where this device was.
//
// @coordinates-with: ReaderJumpHistory.swift, ReadiumLinkHistory.swift,
//   ReadiumEPUBHost+Body.swift

#if canImport(UIKit)
import Foundation
import ReadiumShared

extension ReadiumEPUBHost {
    static func encodeHistoryPlace(_ locator: ReadiumShared.Locator) -> String? {
        try? locator.jsonString()
    }

    static func decodeHistoryPlace(_ json: String) -> ReadiumShared.Locator? {
        (try? ReadiumShared.Locator(jsonString: json)) ?? nil
    }

    /// Installs the book's saved history. `openingAt` is the place the book
    /// opens at (nil: unknown, no sync entry is added); `openedFromSync` says
    /// another device wrote it. Skipped if the host closed (or another open
    /// began) since `session` was taken.
    @MainActor
    func installJumpHistory(
        _ record: ReaderJumpHistoryRecord?, openingAt: ReadiumShared.Locator?, openedFromSync: Bool,
        session: Int
    ) {
        // Not `Task.isCancelled`: SwiftUI can cancel the open task while the
        // reader stays on screen (task 0026); the session tracks its lifetime.
        guard navCommander.historySession == session else { return }
        let router = navCommander.linkHistory
        let history = ReaderJumpHistoryPersister<ReadiumShared.Locator>.restored(
            record, openingAt: openingAt, openedFromSync: openedFromSync, decode: Self.decodeHistoryPlace)
        let persister = ReaderJumpHistoryPersister<ReadiumShared.Locator>(
            key: fingerprint.canonicalKey, store: .shared, history: history,
            encode: Self.encodeHistoryPlace)
        if let place = lastKnownReadiumLocator ?? openingAt { persister.noteLocation(place) }
        router.load(history)
        router.onChange = { [weak persister] in persister?.historyChanged($0) }
        navCommander.historyPersister = persister
        // Task 0247: a visit from an Updates note writes no history until it becomes reading.
        persister.isPaused = viewModel?.isVisiting == true
        // Saves the place it opened at and any sync entry added on open, so a
        // force-quit before the next jump keeps both.
        persister.flush()
    }

    /// Leaving the book or going to the background: save the place too.
    @MainActor
    func flushJumpHistory() {
        if let place = lastKnownReadiumLocator { navCommander.historyPersister?.noteLocation(place) }
        navCommander.historyPersister?.flush()
    }
}
#endif
