// Purpose: `locate` command handler for the shpindle-debug:// scheme (feature
// #74): jumps the active reader to its Nth saved highlight, CU-free.
//
// The handler resolves the active book's fingerprintKey from the reader
// registry, fetches its persisted highlights (the SAME order the annotations
// sheet shows — newest first), picks the `highlightIndex`-th, and posts that
// highlight's saved `Locator` on `.readerNavigateToLocator` — the SAME channel
// a Notes/Highlights row tap uses.
// No-op when no reader is active or no Nth highlight exists. DEBUG-only —
// entire file compiled out of Release.
//
// Split from RealDebugBridgeContext.swift for the 300-line LOC guideline.
//
// @coordinates-with: DebugBridge.swift, DebugCommand.swift,
//   DebugReaderRegistry.swift, PersistenceActor+Highlights.swift,
//   ReaderNotifications.swift, RealDebugBridgeContextTests.swift

#if DEBUG

import Foundation

extension RealDebugBridgeContext {

    /// Feature #74 — drive `.readerNavigateToLocator` for the active reader.
    ///
    /// Resolves the active book's fingerprintKey from
    /// `DebugReaderRegistry.shared.current`, fetches its persisted highlights
    /// (newest-first, the same order the annotations sheet shows), and posts the
    /// `highlightIndex`-th highlight's saved `Locator` on
    /// `.readerNavigateToLocator` — exactly what a Notes/Highlights row tap
    /// does. If no reader is active, or `highlightIndex` is out of range for the
    /// book's highlights, the URL is silently a no-op.
    func locate(highlightIndex: Int) async throws {
        guard let fingerprintKey = DebugReaderRegistry.shared.current?.fingerprintKey else {
            log.info("locate: no active reader — no-op")
            return
        }
        let highlights = try await persistence.fetchHighlights(forBookWithKey: fingerprintKey)
        guard highlightIndex >= 0, highlightIndex < highlights.count else {
            log.info(
                "locate: index \(highlightIndex) out of range (\(highlights.count) highlight(s)) — no-op"
            )
            return
        }
        let locator = highlights[highlightIndex].locator
        NotificationCenter.default.post(
            name: .readerNavigateToLocator,
            object: locator
        )
        log.info(
            "locate: posted readerNavigateToLocator for highlight index \(highlightIndex) of \(highlights.count)"
        )
    }
}

#endif
