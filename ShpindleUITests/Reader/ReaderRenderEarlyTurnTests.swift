// Purpose: Task 0178 — Readium loads the neighbouring spreads only once the
// opened page is on screen. Turns straight after the open, across the chapter
// edge and in both directions, must never show a blank page: a turn that
// outruns the preload waits for its page. A blank page is an uncovered frame
// with no laid-out web view on screen (Readium keeps a spread's web view
// transparent until it has loaded).
//
// The app preloads neighbours alongside the open (hold off). In DEBUG,
// `--hold-neighbour-preload` turns the hold on and never releases it, so every
// turn to a neighbour loads it on demand (the worst case, made certain).
//
// @coordinates-with: ReaderRenderTestCase.swift, ReaderRenderRecorder.swift,
//   Readium/Sources/Navigator/Toolkit/PaginationView.swift

import XCTest

private let appendixHref = "appendix.xhtml"

@MainActor
final class ReaderRenderEarlyTurnTests: ReaderRenderTestCase {

    func testTurnsAcrossTheChapterEdgeRightAfterOpenShowNoBlankPage() {
        launch(position: "chapterEnd")
        let mark = openUntilShown()
        turn(forward: true, swipe: false, until: appendixHref)
        turn(forward: false, swipe: false, until: Self.chapter)
        turn(forward: true, swipe: true, until: appendixHref)
        turn(forward: false, swipe: true, until: Self.chapter)
        assertNoBlankPage(after: mark)
    }

    func testTurnsWhileTheNeighboursAreHeldLoadThemOnDemand() {
        extraLaunchArguments = ["--hold-neighbour-preload"]
        launch(position: "appendix")
        let mark = openUntilShown()
        turn(forward: false, swipe: false, until: Self.chapter)
        turn(forward: true, swipe: false, until: appendixHref)
        turn(forward: false, swipe: true, until: Self.chapter)
        turn(forward: true, swipe: true, until: appendixHref)
        assertNoBlankPage(after: mark)
    }
}

/// Task 0178 item 4: a spread that loads after the open is laid out at the
/// typography of that moment, not the one at open.
@MainActor
final class ReaderRenderEarlyTypographyTests: ReaderRenderTestCase {
    func testAChapterLoadedAfterAFontSizeChangeUsesTheNewSize() throws {
        // Chapter 1 at the default size.
        launch(position: "chapterEnd")
        openBook()
        let before = try currentPage()
        XCTAssertEqual(before.href, Self.chapter)
        app.terminate()

        // Open on the appendix with chapter 1 held back, so it can only load
        // after the font size changes, and enlarge the font straight away.
        extraLaunchArguments = ["--hold-neighbour-preload"]
        launch(position: "appendix")
        _ = openUntilShown()
        XCTAssertTrue(showReaderHUD(in: app))
        app.buttons[AccessibilityID.readerSettingsButton].tap()
        let slider = scrollToFontSize()
        // The track is custom-drawn, not a system slider: drag along it.
        slider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
            forDuration: 0.05,
            thenDragTo: slider.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        )
        let panel = app.otherElements[AccessibilityID.readerSettingsPanel]
        // The list was scrolled to the font row: the first swipes scroll it back.
        for _ in 0 ..< 4 where panel.exists {
            panel.swipeDown()
            _ = panel.waitForDisappearance(timeout: 2)
        }
        XCTAssertFalse(panel.exists, "Display sheet closed")
        let back = app.buttons[AccessibilityID.readerBackButton]
        if back.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.78)).tap()
            XCTAssertTrue(back.waitForDisappearance(timeout: 10), "HUD hidden")
        }

        let mark = events().count
        turn(forward: false, swipe: false, until: Self.chapter)
        // On the chapter's last page, at the larger size (more pages).
        let landed = waitForEvents(after: mark, "chapter 1 at the larger size") {
            $0.compactMap(\.shownPage).last.map { $0.href == Self.chapter && $0.pages > before.pages } == true
        }
        let page = try XCTUnwrap(landed.compactMap(\.shownPage).last)
        XCTAssertEqual(page.page, page.pages - 1, "the turn back lands on the chapter's last page: \(page)")
        assertNoBlankPage(after: mark)
    }
}

extension ReaderRenderTestCase {
    /// Opens the book and returns as soon as the page is uncovered: not at
    /// settle, which would give the neighbours time to load.
    fileprivate func openUntilShown() -> Int {
        let card = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")
        ).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 30), "book card")
        let mark = events().count
        card.tap()
        waitForEvents(after: mark, "the opened page on screen") {
            $0.contains { $0.shownPage != nil }
        }
        return mark
    }

    /// Turns once and waits until a page of `href` is on screen.
    fileprivate func turn(forward: Bool, swipe: Bool, until href: String) {
        let mark = events().count
        let y = screen.height / 2
        if swipe {
            point(screen.width * (forward ? 0.8 : 0.2), y).press(
                forDuration: 0.01, thenDragTo: point(screen.width * (forward ? 0.2 : 0.8), y),
                withVelocity: .fast, thenHoldForDuration: 0
            )
        } else {
            point(screen.width * (forward ? 0.96 : 0.04), y).tap()
        }
        let how = (swipe ? "swipe " : "tap ") + (forward ? "forward" : "back")
        waitForEvents(after: mark, "a \(how) to \(href)", timeout: 30) {
            $0.compactMap(\.shownPage).last?.href == href
        }
    }

    fileprivate func assertNoBlankPage(after mark: Int, file: StaticString = #filePath, line: UInt = #line) {
        let lines = Array(events().dropFirst(mark))
        guard let shown = lines.firstIndex(where: { $0.shownPage != nil }) else {
            return XCTFail("no page was shown", file: file, line: line)
        }
        let isBlank = { (line: RenderEvent) in line.event == "page" && line.covered == false && line.href == nil }
        guard let first = lines[shown...].firstIndex(where: isBlank) else { return }
        let around = lines[max(shown, first - 4) ..< min(lines.count, first + 3)]
            .filter { $0.event == "page" || $0.event == "mark" }
        XCTFail(
            "blank page on screen at t = \(lines[shown...].filter(isBlank).map(\.t)) s; around the first: \(around)",
            file: file, line: line
        )
    }
}
