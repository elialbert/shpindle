// Check that reader chrome covers the page underneath it and routes toolbar
// actions to the notifications observed by ReaderContainerView.
//
// @coordinates-with: ReaderBottomChrome.swift, ReaderChromeButton.swift,
//   ReaderNotifications.swift

import Testing
import Foundation
import SwiftUI
@testable import Shpindle

@Suite("Reader bottom chrome")
struct ReaderBottomChromeTests {

    @MainActor
    @Test("Bottom chrome obscures the page beneath it", arguments: ReaderThemeV2.allCases)
    func backdropObscuresPage(theme: ReaderThemeV2) throws {
        let chrome = ReaderBottomChrome(
            theme: theme,
            progress: .constant(0.4),
            onSeek: { _ in },
            leadingLabel: "Page 12",
            trailingLabel: "18 pages left",
            supportsInkDrawing: true
        )
        let overLightPage = ImageRenderer(content: chrome.frame(width: 390).background(.white))
        let overDarkPage = ImageRenderer(content: chrome.frame(width: 390).background(.black))
        let lightImage = try #require(overLightPage.uiImage?.pngData())
        let darkImage = try #require(overDarkPage.uiImage?.pngData())

        #expect(lightImage == darkImage, "Page color should have no effect on the rendered bar")
    }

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

    @Test("Toolbar notifications are namespaced under shpindle.")
    func notificationsAreNamespaced() {
        for button in ReaderBottomChromeButton.allCases {
            let raw = ReaderBottomChrome.notification(for: button).rawValue
            #expect(raw.hasPrefix("shpindle."))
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
        #expect(ReaderContainerView.supportsInkDrawing(format: .epub) == true)
        #expect(ReaderContainerView.supportsInkDrawing(format: .txt) == false)
        #expect(ReaderContainerView.supportsInkDrawing(format: .md) == false)
        #expect(ReaderContainerView.supportsInkDrawing(format: .pdf) == false)
        #expect(ReaderContainerView.supportsInkDrawing(format: .azw3) == false)
    }
}
