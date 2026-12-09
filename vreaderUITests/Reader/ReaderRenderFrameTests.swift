// Purpose: Task 0051 — frame-sequence checks. From opening a book (or rotating,
// resizing the font, returning to the app) until the picture settles, the
// reader must show only the page the reader was on, and only that page's ink.
//
// @coordinates-with: ReaderRenderTestCase.swift, ReadiumReaderCoordinator+Restore.swift

import XCTest

@MainActor
final class ReaderRenderFrameTests: ReaderRenderTestCase {

    func testColdOpenAndReopenShowOnlyTheInkPage() throws {
        launch(position: "ink")
        let opened = openForFrames()
        let first = try assertOnlyOnePage(opened, "cold open")
        XCTAssertTrue(first.holds(0.30), "should open at the saved place, got \(first)")
        assertInkOnEveryFrame(opened, "cold open")

        closeBook()
        let reopened = openForFrames(inProcess: true)
        XCTAssertEqual(try assertOnlyOnePage(reopened, "reopen"), first)
        assertInkOnEveryFrame(reopened, "reopen")

        // Left a page further into the chapter, then the app is killed.
        turnForward()
        let left = try currentPage()
        closeBook()
        relaunch()
        XCTAssertEqual(
            try assertOnlyOnePage(openForFrames(), "reopen after relaunch"), left
        )
    }

    func testColdOpenAndReopenShowOnlyTheHighlightPage() throws {
        launch(position: "highlight")
        let opened = openForFrames()
        let first = try assertOnlyOnePage(opened, "cold open")
        XCTAssertTrue(first.holds(0.55), "should open at the saved place, got \(first)")
        assertHighlightsStayDrawn(opened, "cold open")

        closeBook()
        let reopened = openForFrames(inProcess: true)
        // Task 0056: the first open must not leave a stale position to be saved.
        XCTAssertEqual(try assertOnlyOnePage(reopened, "reopen"), first)
        assertHighlightsStayDrawn(reopened, "reopen")
    }

    func testNewHighlightIsVisibleAfterReopeningInSameProcess() throws {
        launch(position: "start")
        _ = openForFrames()
        let first = try currentPage()
        XCTAssertEqual(touchPoints()?.visible, 0)

        let paragraph = app.webViews.firstMatch.staticTexts.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Para 003.")
        ).firstMatch
        XCTAssertTrue(paragraph.waitForHittable(timeout: 15))
        let yellow = app.buttons["Yellow highlight"]
        for x in [0.3, 0.5, 0.2] {
            paragraph.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.25)).press(forDuration: 1.3)
            if yellow.waitForExistence(timeout: 5) { break }
        }
        XCTAssertTrue(yellow.exists, "the selection color picker")
        let mark = events().count
        yellow.tap()
        waitForEvents(after: mark, "the new highlight to be drawn") {
            $0.contains { $0.event == "decorations" && $0.visible == 1 }
        }

        closeBook()
        let reopened = openForFrames(inProcess: true)
        XCTAssertEqual(try assertOnlyOnePage(reopened, "reopen"), first)
        assertHighlightsStayDrawn(reopened, "reopen with a newly created highlight")
    }

    /// The three things that can disturb an open reader, in one launch.
    /// Font size goes last: it does not keep the place yet.
    func testBackgroundRotationAndFontSizeKeepThePlace() throws {
        launch(position: "ink")
        openBook()

        // Background and back.
        let before = try currentPage()
        var mark = events().count

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 30))
        app.activate()
        let resumed = waitForEvents(after: mark, "the reader to settle after returning") {
            $0.contains { $0.event == "active" } && $0.last?.event == "settled"
        }

        XCTAssertEqual(Set(resumed.compactMap(\.shownPage)).subtracting([before]), [])
        XCTAssertEqual(try currentPage(), before)
        assertInkMatchesPage(resumed, "after returning")

        // Rotation, both ways.
        mark = events().count
        XCUIDevice.shared.orientation = .landscapeLeft
        let rotated = waitForRepagination(after: mark)
        mark = events().count
        XCUIDevice.shared.orientation = .portrait
        let back = waitForRepagination(after: mark)

        // Task 0056.
        try assertStaysAtPlace(rotated, progression: 0.30, "rotating to landscape")
        try assertStaysAtPlace(back, progression: 0.30, "rotating back to portrait")
        assertNoInkWithoutPage(rotated + back, "rotation")

        // A larger font.
        let beforeResize = try currentPage()
        XCTAssertTrue(showReaderHUD(in: app))
        app.buttons[AccessibilityID.readerSettingsButton].tap()
        let slider = scrollToFontSize()
        mark = events().count
        // The track is custom-drawn, not a system slider: drag along it.
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
            forDuration: 0.05,
            thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        )

        let resized = waitForRepagination(after: mark)
        XCTAssertGreaterThan(try currentPage().pages, beforeResize.pages, "a larger font needs more pages")
        // Found by this harness (task 0051), not fixed here: the reader keeps
        // the same page number in the new layout, which is an earlier place in
        // the text. Remove once fixed.
        let options = XCTExpectedFailure.Options()
        options.isStrict = false
        continueAfterFailure = true
        try XCTExpectFailure("a font size change loses the place", options: options) {
            try assertStaysAtPlace(resized, progression: 0.30, "changing the font size")
        }
    }

    // MARK: - Opening

    /// Opens the book, once more if the first try was so slow that the app gave
    /// up covering the page. `inProcess` retries by closing and reopening;
    /// otherwise the retry is another cold start.
    private func openForFrames(
        inProcess: Bool = false, file: StaticString = #filePath, line: UInt = #line
    ) -> [RenderEvent] {
        var session = openBook(file: file, line: line)
        guard session.hitRestoreFallback else { return session }
        if inProcess { closeBook(file: file, line: line) } else { relaunch() }
        session = openBook(file: file, line: line)
        XCTAssertFalse(
            session.hitRestoreFallback,
            "restoring took over 10 s twice: the saved page was not covered. Loaded machine?",
            file: file, line: line
        )
        return session
    }

    /// Scrolls the Display sheet until the font size track can be touched.
    private func scrollToFontSize() -> XCUIElement {
        let panel = app.otherElements[AccessibilityID.readerSettingsPanel]
        XCTAssertTrue(panel.waitForExistence(timeout: 20), "Display sheet")
        let slider = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Font size")).firstMatch
        for _ in 0..<10 where !(slider.exists && slider.isHittable) {
            // Hold before lifting, so the list does not fling past the row.
            panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).press(
                forDuration: 0.05,
                thenDragTo: panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)),
                withVelocity: .slow, thenHoldForDuration: 0.2
            )
        }
        XCTAssertTrue(slider.waitForHittable(timeout: 10), "font size slider")
        return slider
    }

    // MARK: - Assertions

    /// Between open and settled the user sees one page and nothing else.
    @discardableResult
    private func assertOnlyOnePage(
        _ session: [RenderEvent], _ context: String,
        file: StaticString = #filePath, line: UInt = #line
    ) throws -> RenderPage {
        var shown: [RenderPage] = []
        for page in session.compactMap(\.shownPage) where page != shown.last {
            shown.append(page)
        }
        let settled = try XCTUnwrap(shown.last, "no page shown: \(context)", file: file, line: line)
        XCTAssertEqual(shown, [settled], "pages shown during \(context)", file: file, line: line)
        XCTAssertEqual(settled.href, Self.chapter, file: file, line: line)
        assertInkMatchesPage(session, context, file: file, line: line)
        assertNoInkWithoutPage(session, context, file: file, line: line)
        return settled
    }

    /// No line may show ink that belongs to another page.
    private func assertInkMatchesPage(
        _ session: [RenderEvent], _ context: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        for event in session {
            guard let page = event.shownPage else { continue }
            for ink in event.ink ?? [] {
                XCTAssertTrue(
                    ink.href == page.href && page.holds(ink.progression),
                    "ink for progression \(ink.progression) drawn over \(page) during \(context)",
                    file: file, line: line
                )
            }
        }
    }

    /// Nor may ink be left on an uncovered screen that has no page yet.
    private func assertNoInkWithoutPage(
        _ session: [RenderEvent], _ context: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let bare = session.filter {
            $0.event == "page" && $0.covered == false && $0.page == nil && !($0.ink ?? []).isEmpty
        }
        XCTAssertEqual(bare.count, 0, "ink drawn with no page during \(context)", file: file, line: line)
    }

    /// The page and its ink come up together: no bare page before the ink.
    private func assertInkOnEveryFrame(
        _ session: [RenderEvent], _ context: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let shown = session.filter { $0.shownPage != nil }
        XCTAssertFalse(shown.isEmpty, file: file, line: line)
        XCTAssertEqual(
            shown.map { !($0.ink ?? []).isEmpty }, shown.map { _ in true },
            "ink on each shown frame during \(context)", file: file, line: line
        )
    }

    /// Highlights are already in place when the reader shows the page.
    private func assertHighlightsStayDrawn(
        _ session: [RenderEvent], _ context: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let shown = session.filter {
            $0.event == "decorations" && $0.href == Self.chapter && $0.covered == false
        }
        XCTAssertFalse(shown.isEmpty, "no decoration sample during \(context)", file: file, line: line)
        for sample in shown {
            XCTAssertGreaterThan(
                sample.visible ?? 0, 0,
                "highlights on screen during \(context) (first drawn: \(shown.first?.drawn ?? 0), last drawn: \(shown.last?.drawn ?? 0))",
                file: file, line: line
            )
            XCTAssertEqual(
                sample.removed, shown.first?.removed, "highlights removed during \(context)",
                file: file, line: line
            )
        }
    }

    /// Waits for the chapter to be laid out with a different page count and to
    /// settle there.
    private func waitForRepagination(after mark: Int) -> [RenderEvent] {
        let before = events().prefix(mark).reversed().lazy.compactMap(\.shownPage).first?.pages
        return waitForEvents(after: mark, "a new layout to settle") {
            $0.last?.event == "settled"
                && $0.compactMap(\.shownPage).last.map { $0.pages != before } == true
        }
    }

    /// Re-layout may pass through intermediate page counts, but each one shown
    /// must be at the reader's place (a page either side, for rounding).
    private func assertStaysAtPlace(
        _ session: [RenderEvent], progression: Double, _ context: String,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let shown = session.compactMap(\.shownPage)
        XCTAssertFalse(shown.isEmpty, file: file, line: line)
        for page in shown {
            let target = Int(progression * Double(page.pages))
            XCTAssertLessThanOrEqual(
                abs(page.page - target), 1,
                "\(page) is away from progression \(progression) during \(context)",
                file: file, line: line
            )
            XCTAssertEqual(page.href, Self.chapter, file: file, line: line)
        }
        assertInkMatchesPage(session, context, file: file, line: line)
    }
}
