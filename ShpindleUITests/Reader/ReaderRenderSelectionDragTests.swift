// Purpose: Task 0239 — dragging a selection turns a paginated EPUB page only
// after the finger dwells in the outer margin, one whole page at a time, and
// never again once the finger comes back onto the page. Before, WebKit's
// selection autoscroll slid the chapter a few points at a time as soon as a
// selection on the first or last word of a line came near the edge, and kept
// sliding whichever way the finger went.
//
// The recorder's `slide` is the page's distance from a page boundary: every
// page line of a drag must have 0.
//
// @coordinates-with: ReaderRenderTestCase.swift, TouchPath.swift,
//   Readium/Sources/Navigator/EPUB/SelectionDragPager.swift

import XCTest

@MainActor
final class ReaderRenderSelectionDragTests: ReaderRenderTestCase {
    private var yellow: XCUIElement { app.buttons["Yellow highlight"] }

    /// A selection made on the first or last word of a line and dragged toward
    /// the screen edge, short of the margin zone, never moves the page. Then a
    /// drag into the right margin turns one page, and back across the page
    /// holds it there. Last, a selection whose finger lifts in the margin
    /// right after a turn is highlighted onto the new page.
    func testEdgeWordsNeverTurnAndTheRightMarginTurnsOnceThenHolds() throws {
        launch(position: "plain")
        openBook()
        let start = try currentPage()

        // First word of a line (the text starts 24 pt in), dragged to 18 pt
        // from the edge: past the text, short of the 16 pt zone. (More than
        // the tap recognizer's 10 pt slop, so a press that misses a word is
        // not a tap.)
        var mark = try dragSelection(from: [40], to: 18, hold: 2, "first word")
        try assertStill(on: start, after: mark, "a selection on the first word of a line")
        dismissSelection()

        // Lines end ragged: try a few spots near the right end of a line.
        let start2 = try currentPage()
        mark = try dragSelection(
            from: [40, 55, 70, 85].map { screen.width - $0 }, to: screen.width - 18, hold: 2, "last word")
        try assertStill(on: start2, after: mark, "a selection on the last word of a line")
        dismissSelection()
        XCTAssertEqual(start2, start, "a press that made no selection moved the page")

        // Into the right margin for one dwell, then back across the page.
        mark = events().count
        let y = screen.height * 0.5
        XCTAssertTrue(
            TouchPath(at: CGPoint(x: screen.width / 2, y: y)).hold(1.2)
                .move(to: CGPoint(x: screen.width - 3, y: y), over: 0.4).hold(0.85)
                .move(to: CGPoint(x: screen.width / 2, y: y), over: 0.5).hold(1.5)
                .move(to: CGPoint(x: 40, y: y), over: 0.4).hold(1)
                .perform(),
            "touch path"
        )
        let after = waitForPage(start.page + 1, after: mark, "the right-margin turn")
        assertWholePages(after, from: start.page, to: start.page + 1, "right margin and back")
        XCTAssertTrue(yellow.waitForExistence(timeout: 10), "the selection card after the drag")
        XCTAssertEqual(try currentPage().page, start.page + 1, "still one page on")
        dismissSelection()

        // Review r2: a finger that lifts in the margin right after a turn,
        // without moving, still takes the selection onto the new page.
        let page = try currentPage()
        mark = events().count
        XCTAssertTrue(
            TouchPath(at: CGPoint(x: screen.width / 2, y: screen.height * 0.75)).hold(1.2)
                .move(to: CGPoint(x: screen.width - 3, y: screen.height * 0.4), over: 0.4).hold(0.85)
                .perform(),
            "touch path"
        )
        let lifted = waitForPage(page.page + 1, after: mark, "the turn before the lift")
        assertWholePages(lifted, from: page.page, to: page.page + 1, "lift right after a turn")
        XCTAssertTrue(yellow.waitForHittable(timeout: 10), "the selection card after the lift")
        mark = events().count
        yellow.tap()
        waitForEvents(after: mark, "the highlight reaching the page the turn showed") {
            $0.last { $0.event == "decorations" }.map { ($0.visible ?? 0) > 0 } == true
        }
    }

    /// The left margin turns back one page; back onto the page holds it. Then a
    /// selection carried over a turn is saved as one highlight on both pages.
    func testLeftMarginAndBackThenASelectionAcrossTwoPages() throws {
        launch(position: "plain")
        openBook()
        let start = try currentPage()
        let y = screen.height * 0.5

        var mark = events().count
        XCTAssertTrue(
            TouchPath(at: CGPoint(x: screen.width / 2, y: y)).hold(1.2)
                .move(to: CGPoint(x: 3, y: y), over: 0.4).hold(0.85)
                .move(to: CGPoint(x: screen.width / 2, y: y), over: 0.5).hold(1)
                .move(to: CGPoint(x: screen.width - 40, y: y), over: 0.4).hold(1)
                .perform(),
            "touch path"
        )
        var after = waitForPage(start.page - 1, after: mark, "the left-margin turn")
        assertWholePages(after, from: start.page, to: start.page - 1, "left margin and back")
        XCTAssertTrue(yellow.waitForExistence(timeout: 10), "the selection card after the drag")
        XCTAssertEqual(try currentPage().page, start.page - 1, "still one page back")
        dismissSelection()

        // From the lower half of this page, over the right margin onto the
        // next page's upper half.
        let page = try currentPage()
        mark = events().count
        XCTAssertTrue(
            TouchPath(at: CGPoint(x: screen.width / 2, y: screen.height * 0.75)).hold(1.2)
                .move(to: CGPoint(x: screen.width - 3, y: screen.height * 0.75), over: 0.4).hold(0.85)
                .move(to: CGPoint(x: screen.width / 2, y: screen.height * 0.25), over: 0.6).hold(0.5)
                .perform(),
            "touch path"
        )
        after = waitForPage(page.page + 1, after: mark, "the turn inside the selection")
        assertWholePages(after, from: page.page, to: page.page + 1, "selection across two pages")
        XCTAssertTrue(yellow.waitForHittable(timeout: 10), "the selection card for the two-page selection")
        mark = events().count
        yellow.tap()
        waitForEvents(after: mark, "the highlight on the second page") {
            $0.last { $0.event == "decorations" }.map { ($0.visible ?? 0) > 0 } == true
        }
        mark = events().count
        turnBack("onto the first page of the highlight")
        waitForEvents(after: mark, "the highlight on the first page") {
            $0.last { $0.event == "decorations" }.map { ($0.visible ?? 0) > 0 } == true
        }
    }

    // MARK: - Helpers

    /// Long-presses at the first of `xs` (then the next ones) until a selection
    /// exists, drags to `toX` and holds. Returns the log mark from before the
    /// attempt that made the selection.
    private func dragSelection(
        from xs: [CGFloat], to toX: CGFloat, hold: TimeInterval, _ what: String,
        file: StaticString = #filePath, line: UInt = #line
    ) throws -> Int {
        // Not every spot is on a word.
        for fraction in [0.5, 0.47, 0.53, 0.44] {
            let y = screen.height * fraction
            for fromX in xs {
                let mark = events().count
                XCTAssertTrue(
                    TouchPath(at: CGPoint(x: fromX, y: y)).hold(1.2)
                        .move(to: CGPoint(x: toX, y: y), over: 0.3).hold(hold)
                        .perform(),
                    "touch path", file: file, line: line
                )
                // The card comes up when the finger lifts.
                if yellow.waitForExistence(timeout: 2) { return mark }
                // A miss can drag the page a little; let it settle back.
                waitForEvents(after: mark, "a missed press to settle", file: file, line: line) {
                    !$0.contains { $0.event == "page" } || $0.last?.event == "settled"
                }
            }
        }
        XCTFail("no selection on the \(what)", file: file, line: line)
        return events().count
    }

    /// Taps the middle of the page: with a selection, the tap only clears it.
    private func dismissSelection() {
        blankPoint().tap()
        XCTAssertTrue(yellow.waitForDisappearance(timeout: 10), "the selection card goes")
    }

    private func assertStill(
        on page: RenderPage, after mark: Int, _ what: String, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        XCTAssertEqual(try currentPage(), page, what, file: file, line: line)
        let slides = events().dropFirst(mark).filter { $0.event == "page" && $0.covered == false }
            .compactMap(\.slide).filter { $0 != 0 }
        XCTAssertEqual(slides, [], "\(what): the page slid", file: file, line: line)
    }

    /// Waits for the reader to settle (after the touch path ended) on `page`.
    private func waitForPage(_ page: Int, after mark: Int, _ what: String) -> [RenderEvent] {
        waitForEvents(after: mark, what, timeout: 30) {
            $0.last?.event == "settled" && $0.last(where: { $0.shownPage != nil })?.shownPage?.page == page
        }
    }

    /// Every page shown during the drag was `from` or `to`, on a boundary.
    private func assertWholePages(
        _ lines: [RenderEvent], from: Int, to: Int, _ what: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let pages = lines.filter { $0.event == "page" && $0.covered == false }
        XCTAssertEqual(pages.compactMap(\.slide).filter { $0 != 0 }, [], "\(what): the page slid", file: file, line: line)
        XCTAssertEqual(
            Set(pages.compactMap(\.page)).subtracting([from, to]), [], "\(what): paged on", file: file, line: line
        )
        XCTAssertEqual(pages.last?.page, to, what, file: file, line: line)
    }
}
