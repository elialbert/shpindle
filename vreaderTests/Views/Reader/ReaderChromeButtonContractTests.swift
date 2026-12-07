// Purpose: Feature #60 WI-6 — pins the button-slot contract for the
// new reader chrome (top + bottom). The chrome views consume these
// enums declaratively so the order in which buttons appear matches
// the design bundle's `vreader-reader.jsx` definitions:
//
//   - Top: back / title / search / bookmark / more
//   - Bottom toolbar: Contents / Notes / Display / AI (AI gets the
//     accent)
//
// A regression that swaps the order, drops a case, or adds an
// unrelated case fails here before any SwiftUI render path runs.

import Testing
import Foundation
@testable import vreader

@Suite("Feature #60 WI-6 — Reader chrome button contract")
struct ReaderChromeButtonContractTests {

    // MARK: - Top chrome slots

    @Test("Top chrome has exactly 5 slots")
    func topChromeSlotCount() {
        #expect(ReaderTopChromeSlot.allCases.count == 5)
    }

    @Test("Top chrome slot order matches design bundle")
    func topChromeOrder() {
        // Mirrors `vreader-reader.jsx:ReaderTopChrome`: leading back · title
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
}

@Suite("Task 0011 — Reader chrome fades in lockstep with status bar")
struct ReaderChromeStatusBarTimingTests {

    private static func loadSource(
        _ relativePath: String,
        testFilePath: String = #filePath
    ) throws -> String {
        let repoRoot = URL(fileURLWithPath: testFilePath)
            .deletingLastPathComponent() // Reader/
            .deletingLastPathComponent() // Views/
            .deletingLastPathComponent() // vreaderTests/
            .deletingLastPathComponent() // repo root
        return try String(
            contentsOf: repoRoot.appendingPathComponent(relativePath),
            encoding: .utf8
        )
    }

    @Test("Top chrome overlay fades in place above content instead of sliding a full-height Spacer")
    func topChromeUsesOpacityTransitionWithExplicitZIndex() throws {
        let source = try Self.loadSource("vreader/Views/Reader/ReaderContainerView.swift")
        let overlayBlock = try #require(
            source.range(of: "if isChromeVisible && !isDrawModeActive {").map {
                String(source[$0.lowerBound...].prefix(320))
            }
        )
        #expect(!overlayBlock.contains(".move(edge: .top)"))
        #expect(overlayBlock.contains("ReaderChromeTiming.transition"))
        #expect(overlayBlock.contains(".zIndex("))
    }

    @Test("Bottom chrome overlay in ReadiumEPUBHost fades in place above content")
    func bottomChromeUsesOpacityTransitionWithExplicitZIndex() throws {
        let source = try Self.loadSource("vreader/Views/Reader/ReadiumEPUBHost.swift")
        let overlayBlock = try #require(
            source.range(of: "if isBottomChromeVisible {").map {
                String(source[$0.lowerBound...].prefix(260))
            }
        )
        #expect(!overlayBlock.contains(".move(edge: .bottom)"))
        #expect(overlayBlock.contains("ReaderChromeTiming.transition"))
        #expect(overlayBlock.contains(".zIndex("))
    }

    @Test("Chrome toggle and status bar share one state and ReaderChromeTiming animation")
    func chromeToggleDrivesStatusBarAndOverlaysTogether() throws {
        #expect(ReaderChromeTiming.duration == 0.25)
        let source = try Self.loadSource("vreader/Views/Reader/ReaderContainerView.swift")
        #expect(source.contains(".statusBarHidden(!isChromeVisible)"))
        let toggleBlock = try #require(
            source.range(of: "private func toggleChrome()").map {
                String(source[$0.lowerBound...].prefix(240))
            }
        )
        #expect(toggleBlock.contains("withAnimation(ReaderChromeTiming.animation)"))
    }
}
