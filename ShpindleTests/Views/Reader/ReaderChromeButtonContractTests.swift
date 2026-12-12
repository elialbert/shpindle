// Purpose: Feature #60 WI-6 — pins the button-slot contract for the
// new reader chrome (top + bottom). The chrome views consume these
// enums declaratively so the order in which buttons appear matches
// the design bundle's `shpindle-reader.jsx` definitions:
//
//   - Top: back / title / search / bookmark / more
//   - Bottom toolbar: Contents / Notes / Display / AI (AI gets the
//     accent)
//
// A regression that swaps the order, drops a case, or adds an
// unrelated case fails here before any SwiftUI render path runs.

import Testing
import Foundation
@testable import Shpindle

@Suite("Feature #60 WI-6 — Reader chrome button contract")
struct ReaderChromeButtonContractTests {

    // MARK: - Top chrome slots

    @Test("Top chrome has exactly 5 slots")
    func topChromeSlotCount() {
        #expect(ReaderTopChromeSlot.allCases.count == 5)
    }

    @Test("Top chrome slot order matches design bundle")
    func topChromeOrder() {
        // Mirrors `shpindle-reader.jsx:ReaderTopChrome`: leading back · title
        // (center, flex) · trailing search + bookmark + more.
        #expect(ReaderTopChromeSlot.allCases == [
            .back, .title, .search, .bookmark, .more,
        ])
    }

    // MARK: - Bottom chrome toolbar buttons

    @Test("Bottom chrome toolbar has exactly 4 buttons")
    func bottomChromeButtonCount() {
        #expect(ReaderBottomChromeButton.allCases.count == 4)
    }

    @Test("Bottom chrome button order matches design bundle")
    func bottomChromeOrder() {
        // TOC / Highlights (Notes) / Draw (Ink) / Aa (Display).
        #expect(ReaderBottomChromeButton.allCases == [.contents, .notes, .draw, .display])
    }

    @Test("No bottom toolbar button is an accent button")
    func bottomChromeNoAccent() {
        for button in ReaderBottomChromeButton.allCases {
            #expect(!button.isAccent)
        }
    }

    // MARK: - Accessibility identifiers

    @Test("Top chrome slots expose stable accessibility identifiers")
    func topChromeAccessibilityIdentifiers() {
        // XCUITest harnesses + verify-cron snapshots rely on these
        // identifiers; pin them so renames surface here.
        #expect(ReaderTopChromeSlot.back.accessibilityIdentifier == "readerBackButton")
        #expect(ReaderTopChromeSlot.title.accessibilityIdentifier == "readerTitleLabel")
        #expect(ReaderTopChromeSlot.search.accessibilityIdentifier == "readerSearchButton")
        #expect(ReaderTopChromeSlot.bookmark.accessibilityIdentifier == "readerBookmarkButton")
        #expect(ReaderTopChromeSlot.more.accessibilityIdentifier == "readerMoreButton")
    }

    @Test("Bottom chrome buttons expose stable accessibility identifiers")
    func bottomChromeAccessibilityIdentifiers() {
        #expect(ReaderBottomChromeButton.contents.accessibilityIdentifier == "readerContentsButton")
        #expect(ReaderBottomChromeButton.notes.accessibilityIdentifier == "readerNotesButton")
        #expect(ReaderBottomChromeButton.draw.accessibilityIdentifier == "readerDrawButton")
        #expect(ReaderBottomChromeButton.display.accessibilityIdentifier == "readerDisplayButton")
    }

    @Test("Reader chrome fade timing matches status bar duration")
    func chromeFadeTimingDuration() {
        #expect(ReaderChromeTiming.duration == 0.25)
    }
}
