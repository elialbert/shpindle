// Purpose: Task 0044 — the selection menu hides while a handle is dragged or
// the selection changes, and is placed clear of the selection.

import CoreGraphics
import Testing
@testable import vreader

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
