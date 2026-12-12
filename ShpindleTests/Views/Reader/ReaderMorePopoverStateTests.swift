// Purpose: Feature #60 WI-6c — pins the More-menu popover's
// state-driven sub-detail text. `shpindle-more.jsx` updates each
// designed row's secondary line as state changes ("Start text-to-speech" →
// "Playing · System voice"). The
// pure mapping is pinned here so a render regression is caught
// without a SwiftUI host.
//
// Design source:
// `dev-docs/designs/shpindle-fidelity-v1/project/shpindle-more.jsx`
// (the `Row sub={...}` expressions) +
// `design-notes/reader-search-and-more-menu.md` §2.
//
// @coordinates-with: ReaderMorePopover.swift, ReaderMoreMenuRow.swift

import Testing
@testable import Shpindle

@Suite("Feature #60 WI-6c — ReaderMorePopover sub-detail text")
struct ReaderMorePopoverStateTests {

    // MARK: - Read aloud

    @Test("Read aloud sub-detail is the idle prompt when TTS is not playing")
    func readAloudSubIdle() {
        let sub = ReaderMoreMenuRow.readAloud.subDetail(
            ttsPlaying: false
        )
        #expect(sub == "Start text-to-speech")
    }

    @Test("Read aloud sub-detail reflects the playing state")
    func readAloudSubPlaying() {
        let sub = ReaderMoreMenuRow.readAloud.subDetail(
            ttsPlaying: true
        )
        #expect(sub == "Playing \u{00b7} System voice")
    }

    // MARK: - Book actions (static / nil sub-detail)

    @Test("Book details has no sub-detail")
    func bookDetailsNoSub() {
        let sub = ReaderMoreMenuRow.bookDetails.subDetail(
            ttsPlaying: false
        )
        #expect(sub == nil)
    }

    @Test("Share book has no sub-detail")
    func shareBookNoSub() {
        let sub = ReaderMoreMenuRow.shareBook.subDetail(
            ttsPlaying: false
        )
        #expect(sub == nil)
    }

    @Test("Export annotations sub-detail lists the formats")
    func exportSub() {
        let sub = ReaderMoreMenuRow.exportAnnotations.subDetail(
            ttsPlaying: false
        )
        #expect(sub == "Markdown \u{00b7} JSON \u{00b7} Shpindle JSON")
    }

    // MARK: - Active (accent-tinted) state

    @Test("Read aloud row is active only while TTS is playing")
    func readAloudActive() {
        // The design accent-tints the icon background of an active
        // row. Read aloud is active iff TTS is playing.
        #expect(ReaderMoreMenuRow.readAloud.isActive(
            ttsPlaying: true
        ))
        #expect(!ReaderMoreMenuRow.readAloud.isActive(
            ttsPlaying: false
        ))
    }

    @Test("Static rows are never active")
    func staticRowsNeverActive() {
        for row in [ReaderMoreMenuRow.bookDetails, .shareBook, .exportAnnotations] {
            #expect(!row.isActive(ttsPlaying: true), "row \(row) should not be active")
        }
    }
}
