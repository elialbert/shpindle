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
    /// opens at (nil: unknown, no sync entry is added).
    @MainActor
    func installJumpHistory(_ record: ReaderJumpHistoryRecord?, openingAt: ReadiumShared.Locator?) {
        let router = navCommander.linkHistory
        let history = ReaderJumpHistoryPersister<ReadiumShared.Locator>.restored(
            record, openingAt: openingAt, decode: Self.decodeHistoryPlace)
        let persister = ReaderJumpHistoryPersister<ReadiumShared.Locator>(
            key: fingerprint.canonicalKey, store: .shared, history: history,
            encode: Self.encodeHistoryPlace)
        if let place = lastKnownReadiumLocator ?? openingAt { persister.noteLocation(place) }
        router.load(history)
        router.onChange = { [weak persister] in persister?.historyChanged($0) }
        navCommander.historyPersister = persister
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
