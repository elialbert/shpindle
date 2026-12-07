// Purpose: Feature #60 WI-6b — pins the bottom-chrome toolbar's
// button → notification routing. `ReaderContainerView` observes these
// four notifications and presents the matching sheet/panel; a swapped
// mapping would silently open the wrong surface, so the contract is
// pinned here before any SwiftUI render path runs.
//
// @coordinates-with: ReaderBottomChrome.swift, ReaderChromeButton.swift,
//   ReaderNotifications.swift

import Testing
import Foundation
@testable import vreader

@Suite("Feature #60 WI-6b — ReaderBottomChrome toolbar routing")
struct ReaderBottomChromeTests {

    @Test("Contents button posts .readerOpenContents")
    func contentsRoutesToOpenContents() {
        #expect(ReaderBottomChrome.notification(for: .contents) == .readerOpenContents)
    }

    @Test("Notes button posts .readerOpenNotes")
    func notesRoutesToOpenNotes() {
        #expect(ReaderBottomChrome.notification(for: .notes) == .readerOpenNotes)
    }

    @Test("Draw button posts .readerToggleDrawMode")
    func drawRoutesToToggleDrawMode() {
        #expect(ReaderBottomChrome.notification(for: .draw) == .readerToggleDrawMode)
    }

    @Test("Display button posts .readerOpenDisplay")
    func displayRoutesToOpenDisplay() {
        #expect(ReaderBottomChrome.notification(for: .display) == .readerOpenDisplay)
    }

    @Test("Every toolbar button maps to a distinct notification")
    func everyButtonMapsToDistinctNotification() {
        // Exhaustive over the enum — a future 5th button without a
        // mapping, or a duplicated mapping, fails here.
        let names = ReaderBottomChromeButton.allCases.map {
            ReaderBottomChrome.notification(for: $0)
        }
        #expect(Set(names).count == ReaderBottomChromeButton.allCases.count)
    }

    @Test("Toolbar notifications are namespaced under vreader.")
    func notificationsAreNamespaced() {
        for button in ReaderBottomChromeButton.allCases {
            let raw = ReaderBottomChrome.notification(for: button).rawValue
            #expect(raw.hasPrefix("vreader."))
        }
    }

    @Test("Finding #9: Draw button is only visible when the active engine supports ink drawing")
    func drawButtonGatedByEngineSupport() {
        #expect(
            ReaderBottomChrome.visibleButtons(supportsInkDrawing: true)
                == [.contents, .notes, .draw, .display]
        )
        #expect(
            ReaderBottomChrome.visibleButtons(supportsInkDrawing: false)
                == [.contents, .notes, .display]
        )
    }

    @Test("Finding #9: Only the Readium EPUB engine enables ink drawing")
    func inkDrawingOnlyEnabledForReadiumEPUBEngine() {
        #expect(ReaderContainerView.supportsInkDrawing(format: .epub, readiumFlagEnabled: true) == true)
        #expect(ReaderContainerView.supportsInkDrawing(format: .epub, readiumFlagEnabled: false) == false)
        #expect(ReaderContainerView.supportsInkDrawing(format: .txt, readiumFlagEnabled: true) == false)
        #expect(ReaderContainerView.supportsInkDrawing(format: .md, readiumFlagEnabled: true) == false)
        #expect(ReaderContainerView.supportsInkDrawing(format: .pdf, readiumFlagEnabled: true) == false)
        #expect(ReaderContainerView.supportsInkDrawing(format: .azw3, readiumFlagEnabled: true) == false)
    }
}
