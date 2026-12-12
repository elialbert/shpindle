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

    private func shownMenu() -> SelectionMenuState {
        var menu = SelectionMenuState()
        menu.selectionChanged()
        menu.settle(revision: menu.revision)
        return menu
    }

    @Test("The menu shows once a new selection settles")
    func showsAfterSettle() {
        var menu = SelectionMenuState()
        menu.selectionChanged()
        #expect(!menu.isMenuVisible)
        menu.settle(revision: menu.revision)
        #expect(menu.isMenuVisible)
    }

    @Test("Hidden for a whole handle drag, even when the finger pauses; back after lift")
    func hiddenDuringDrag() {
        var menu = shownMenu()
        menu.touchBegan()
        #expect(!menu.isMenuVisible)

        menu.selectionChanged()
        menu.settle(revision: menu.revision)
        #expect(!menu.isMenuVisible)

        menu.touchEnded()
        #expect(!menu.isMenuVisible)
        menu.settle(revision: menu.revision)
        #expect(menu.isMenuVisible)
    }

    @Test("A timer from before the latest selection change does not show the menu")
    func staleTimerIgnored() {
        var menu = SelectionMenuState()
        menu.selectionChanged()
        let stale = menu.revision
        menu.selectionChanged()
        menu.settle(revision: stale)
        #expect(!menu.isMenuVisible)
    }
}

@Suite("Task 0090 — selection menu settle delays")
struct SelectionMenuDelayTests {

    @Test("After a finger lift the menu waits long enough for Readium's trailing selection message")
    func liftDelayIsShort() {
        var menu = SelectionMenuState()
        menu.touchBegan()
        menu.selectionChanged()
        menu.touchEnded()
        #expect(menu.settleDelay == SelectionMenuState.liftDelay)
        #expect(SelectionMenuState.liftDelay >= .milliseconds(120))
        #expect(SelectionMenuState.liftDelay <= .milliseconds(150))
    }

    @Test("A selection change with no finger down shows the menu quickly but still coalesces a burst")
    func changeDelayCoalesces() {
        var menu = SelectionMenuState()
        menu.selectionChanged()
        #expect(menu.settleDelay == SelectionMenuState.changeDelay)
        #expect(SelectionMenuState.changeDelay < SelectionMenuState.liftDelay)
        #expect(SelectionMenuState.changeDelay >= .milliseconds(50))
    }

    @Test("A trailing change after the lift restarts the wait with the change delay")
    func trailingChangeAfterLift() {
        var menu = SelectionMenuState()
        menu.touchBegan()
        menu.touchEnded()
        let lift = menu.revision
        menu.selectionChanged()
        #expect(menu.settleDelay == SelectionMenuState.changeDelay)
        menu.settle(revision: lift)
        #expect(!menu.isMenuVisible)
        menu.settle(revision: menu.revision)
        #expect(menu.isMenuVisible)
    }

    @Test("Both delays are well under the old 300 ms")
    func fasterThanBefore() {
        #expect(SelectionMenuState.liftDelay < .milliseconds(300))
        #expect(SelectionMenuState.changeDelay < .milliseconds(300))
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
