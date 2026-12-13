// Purpose: Task 0044 — the selection menu hides while a handle is dragged or
// the selection changes, and is placed clear of the selection.

import CoreGraphics
import Foundation
import PDFKit
import Testing
import UIKit
@testable import Shpindle

@Suite("Task 0044 — selection menu visibility")
struct SelectionMenuStateTests {

    @Test("Hidden for a whole handle drag; back after lift")
    func hiddenDuringDrag() {
        var menu = SelectionMenuState()
        #expect(menu.isMenuVisible)
        menu.touchBegan()
        #expect(!menu.isMenuVisible)
        menu.touchEnded()
        #expect(menu.isMenuVisible)
    }
}

@Suite("Task 0184 — selection menu shows without waiting")
struct SelectionMenuLatencyTests {

    @Test("The menu shows the moment the finger that made the selection lifts")
    func showsAtLift() {
        var menu = SelectionMenuState()
        menu.touchBegan()
        #expect(menu.acceptsRequest(for: "word", at: 0))
        #expect(!menu.isMenuVisible)
        menu.touchEnded()
        #expect(menu.isMenuVisible)
    }

    @Test("A selection with no touch seen (VoiceOver, a keyboard) shows at once")
    func untouchedSelectionShows() {
        let menu = SelectionMenuState()
        #expect(menu.acceptsRequest(for: "word", at: 0))
        #expect(menu.isMenuVisible)
    }
}

@Suite("Task 0184 — a closed menu stays closed")
struct SelectionMenuResurrectionTests {

    private func closed(_ text: String = "word", at time: Double = 10) -> SelectionMenuState {
        var menu = SelectionMenuState()
        menu.touchBegan()
        menu.touchEnded()
        menu.dismissed(selection: text, at: time)
        return menu
    }

    @Test("A late request for the closed selection does not bring the menu back")
    func lateRequestAfterDismissIgnored() {
        let menu = closed()
        #expect(!menu.acceptsRequest(for: "word", at: 10.05))
        #expect(!menu.acceptsRequest(for: "word", at: 10.4))
    }

    @Test("The next touch (a new long press or handle drag) takes requests again")
    func nextTouchAcceptsAgain() {
        var menu = closed()
        menu.touchBegan()
        #expect(menu.acceptsRequest(for: "word", at: 10.1))
        menu.touchEnded()
        #expect(menu.acceptsRequest(for: "word", at: 10.2))
        #expect(menu.isMenuVisible)
    }
}

@Suite("Task 0194 — selections without a touch after a dismiss")
struct SelectionMenuNonTouchTests {

    private func closed(_ text: String? = "word", at time: Double = 10) -> SelectionMenuState {
        var menu = SelectionMenuState()
        menu.dismissed(selection: text, at: time)
        return menu
    }

    @Test("A different selection with no touch (VoiceOver, keyboard) shows a menu")
    func differentSelectionShows() {
        #expect(closed().acceptsRequest(for: "another", at: 10.01))
    }

    @Test("The same text selected again after the window shows a menu")
    func sameTextAfterWindowShows() {
        let menu = closed()
        let later = 10 + SelectionMenuState.resurrectionWindow + 0.01
        #expect(menu.acceptsRequest(for: "word", at: later))
    }

    @Test("A cleared selection makes the next request, even the same text, a new one")
    func clearedSelectionAccepts() {
        var menu = closed()
        menu.selectionCleared()
        #expect(menu.acceptsRequest(for: "word", at: 10.01))
    }

    @Test("A close with an unknown selection still ignores a late request, then expires")
    func unknownSelection() {
        let menu = closed(nil)
        #expect(!menu.acceptsRequest(for: "word", at: 10.1))
        #expect(menu.acceptsRequest(for: "word", at: 11))
    }
}

@Suite("Task 0090 — selection menu timing")
struct SelectionMenuTimingTests {

    @Test("A long press: the word is selected under the finger, the menu waits for the lift")
    func longPress() {
        var timing = SelectionMenuTiming(requestAt: 10.55, touchDownAt: 10.0)
        timing.touchEnded(at: 11.0)
        let metrics = timing.metrics(shownAt: 11.1)
        #expect(abs((metrics["touchDownToRequest"] ?? -1) - 550) < 0.001)
        #expect(abs((metrics["touchUpToShown"] ?? -1) - 100) < 0.001)
        #expect(abs((metrics["requestToShown"] ?? -1) - 550) < 0.001)
        #expect(metrics["touchUpToRequest"] == nil)
        #expect(metrics["requests"] == 1)
    }

    @Test("A selection that arrives after the lift reports the bridge's delay")
    func requestAfterLift() {
        var timing = SelectionMenuTiming(requestAt: 5.06, touchDownAt: 4.0, touchUpAt: 5.0)
        timing.requested()
        let metrics = timing.metrics(shownAt: 5.2)
        #expect(abs((metrics["touchUpToRequest"] ?? -1) - 60) < 0.001)
        #expect(abs((metrics["touchUpToShown"] ?? -1) - 200) < 0.001)
        #expect(abs((metrics["touchDownToRequest"] ?? -1) - 1060) < 0.001)
        #expect(metrics["requests"] == 2)
    }

    @Test("Without touches only the request-to-shown time is reported")
    func noTouches() {
        let metrics = SelectionMenuTiming(requestAt: 1).metrics(shownAt: 1.3)
        #expect(Set(metrics.keys) == ["requestToShown", "requests"])
    }
}

@Suite("Task 0044 — selection menu placement")
struct SelectionMenuPlacementTests {

    private let bounds = CGRect(x: 0, y: 60, width: 400, height: 740)
    private let card = CGSize(width: 364, height: 180)

    private func place(_ selection: CGRect?) -> CGRect {
        SelectionMenuPlacement.frame(selection: selection, cardSize: card, bounds: bounds)
    }

    @Test("Above the selection, clear of its handles, when there is room")
    func above() {
        let selection = CGRect(x: 40, y: 500, width: 200, height: 40)
        let frame = place(selection)
        #expect(frame.maxY == selection.minY - SelectionMenuPlacement.handleClearance)
        #expect(bounds.contains(frame))
    }

    @Test("Flips below for a selection near the top")
    func flipsBelow() {
        let selection = CGRect(x: 40, y: 100, width: 200, height: 40)
        let frame = place(selection)
        #expect(frame.minY == selection.maxY + SelectionMenuPlacement.handleClearance)
        #expect(bounds.contains(frame))
    }

    @Test("A selection with no room on either side pins the card to the roomier edge")
    func tallSelection() {
        let moreBelow = place(CGRect(x: 20, y: 150, width: 300, height: 500))
        #expect(moreBelow.maxY == bounds.maxY - SelectionMenuPlacement.edgeMargin)

        let moreAbove = place(CGRect(x: 20, y: 220, width: 300, height: 500))
        #expect(moreAbove.minY == bounds.minY + SelectionMenuPlacement.edgeMargin)
    }

    @Test("Stays on screen horizontally and when the selection is scrolled away")
    func staysOnScreen() {
        let narrow = CGSize(width: 200, height: 100)
        for selection in [
            CGRect(x: 0, y: 400, width: 10, height: 20),
            CGRect(x: 395, y: 400, width: 5, height: 20),
            CGRect(x: 100, y: -300, width: 50, height: 20),
            CGRect(x: 100, y: 1500, width: 50, height: 20),
        ] {
            let frame = SelectionMenuPlacement.frame(selection: selection, cardSize: narrow, bounds: bounds)
            #expect(bounds.contains(frame), "\(selection) → \(frame)")
        }
    }

    @Test("Without a selection rect the card sits near the bottom")
    func fallback() {
        let frame = place(nil)
        #expect(frame.maxY == bounds.maxY - SelectionMenuPlacement.fallbackBottomInset)
        #expect(frame.midX == bounds.midX)
    }
}

@Suite("Task 0044 — selection menu and bottom bar")
struct SelectionMenuObstructionTests {

    private let screen = CGRect(x: 0, y: 0, width: 400, height: 800)

    @Test("A bottom bar shrinks the area, so the card ends above it")
    func staysAboveBottomBar() {
        let bounds = SelectionMenuPlacement.visibleBounds(
            container: screen, safe: screen, bottomObstructionTop: 680
        )
        let card = SelectionMenuPlacement.frame(
            selection: CGRect(x: 100, y: 40, width: 80, height: 500),
            cardSize: CGSize(width: 360, height: 180),
            bounds: bounds
        )
        #expect(card.maxY <= 680)
    }

    @Test("Without a bar the safe area is used")
    func noBar() {
        let safe = CGRect(x: 0, y: 60, width: 400, height: 700)
        #expect(SelectionMenuPlacement.visibleBounds(
            container: screen, safe: safe, bottomObstructionTop: nil
        ) == safe)
    }
}

@Suite("Task 0044 — PDF menu and scrolling")
@MainActor
struct PDFSelectionMenuScrollTests {

    /// Selection posts caused by one scroll step over a selected word.
    private func postsOnScroll(menuActive: Bool) throws -> Int {
        let word = "Zyzzyva"
        let page = CGRect(x: 0, y: 0, width: 300, height: 400)
        let data = UIGraphicsPDFRenderer(bounds: page).pdfData { context in
            context.beginPage()
            (word as NSString).draw(
                at: CGPoint(x: 40, y: 40),
                withAttributes: [.font: UIFont.systemFont(ofSize: 24)]
            )
        }
        let document = try #require(PDFDocument(data: data))
        let pdfView = PDFView(frame: page)
        pdfView.document = document
        pdfView.setCurrentSelection(
            try #require(document.findString(word, withOptions: []).first), animate: false
        )
        let coordinator = PDFViewBridge.Coordinator()
        coordinator.pdfView = pdfView
        coordinator.isSelectionMenuActive = menuActive

        final class Counter: @unchecked Sendable { var count = 0 }
        let counter = Counter()
        let observer = NotificationCenter.default.addObserver(
            forName: .readerTextSelected, object: nil, queue: nil
        ) { note in
            if (note.object as? ReaderSelectionEvent)?.selectedText == word { counter.count += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        coordinator.selectionDidScroll()
        return counter.count
    }

    @Test("A closed menu is not brought back by scrolling")
    func closedMenuStaysClosed() throws {
        #expect(try postsOnScroll(menuActive: false) == 0)
    }

    @Test("An open menu follows the selection")
    func openMenuFollows() throws {
        #expect(try postsOnScroll(menuActive: true) == 1)
    }
}

@MainActor
@Suite("Task 0184 — selection menu timing with an in-place menu")
struct SelectionMenuTraceTests {

    @Test("A request while the menu is up moves it; it does not start a sample that never ends")
    func requestWhileShownIsNotASample() {
        let trace = SelectionMenuTrace()
        trace.touchBegan(at: 0)
        trace.requested(at: 0.5)
        #expect(trace.isTiming)
        trace.touchEnded(at: 0.7)
        trace.shown(at: 0.71)
        #expect(!trace.isTiming)

        trace.requested(at: 0.8)
        #expect(!trace.isTiming)
    }

    @Test("Once the menu hides (a handle drag), the next request is a new sample")
    func requestAfterHideIsASample() {
        let trace = SelectionMenuTrace()
        trace.requested(at: 0.5)
        trace.shown(at: 0.6)
        // Production order: the touch is seen before SwiftUI reports the hide,
        // and a PDF selection request can arrive in between.
        trace.touchBegan(at: 1)
        trace.requested(at: 1.2)
        #expect(trace.isTiming)
        trace.hidden()
        #expect(trace.isTiming)
    }

    @Test("A menu closed by an action leaves no sample for the next selection to join")
    func closedMenuStartsFresh() {
        let trace = SelectionMenuTrace()
        trace.requested(at: 0.5)
        trace.shown(at: 0.6)
        trace.requested(at: 0.7)
        trace.hidden()
        #expect(!trace.isTiming)
        trace.requested(at: 3)
        #expect(trace.isTiming)
    }
}
