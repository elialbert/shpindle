// Purpose: Task 0178 — Readium loads the neighbouring spreads only once the
// opened page is on screen. Turns straight after the open, across the chapter
// edge and in both directions, must never show a blank page: a turn that
// outruns the preload waits for its page. A blank page is an uncovered frame
// with no laid-out web view on screen (Readium keeps a spread's web view
// transparent until it has loaded).
//
// `--hold-neighbour-preload` keeps the hold for the whole session, so every
// turn to a neighbour loads it on demand (the worst case, made certain).
//
// @coordinates-with: ReaderRenderTestCase.swift, ReaderRenderRecorder.swift,
//   Readium/Sources/Navigator/Toolkit/PaginationView.swift

import XCTest

@MainActor
final class ReaderRenderEarlyTurnTests: ReaderRenderTestCase {
    private static let appendix = "appendix.xhtml"

    func testTurnsAcrossTheChapterEdgeRightAfterOpenShowNoBlankPage() {
        launch(position: "chapterEnd")
        let mark = openUntilShown()
        turn(forward: true, swipe: false, until: Self.appendix)
        turn(forward: false, swipe: false, until: Self.chapter)
        turn(forward: true, swipe: true, until: Self.appendix)
        turn(forward: false, swipe: true, until: Self.chapter)
        assertNoBlankPage(after: mark)
    }

    func testTurnsWhileTheNeighboursAreHeldLoadThemOnDemand() {
        extraLaunchArguments = ["--hold-neighbour-preload"]
        launch(position: "appendix")
        let mark = openUntilShown()
        turn(forward: false, swipe: false, until: Self.chapter)
        turn(forward: true, swipe: false, until: Self.appendix)
        turn(forward: false, swipe: true, until: Self.chapter)
        turn(forward: true, swipe: true, until: Self.appendix)
        assertNoBlankPage(after: mark)
    }

    // MARK: - Helpers

    /// Opens the book and returns as soon as the page is uncovered: not at
    /// settle, which would give the neighbours time to load.
    private func openUntilShown() -> Int {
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
    private func turn(forward: Bool, swipe: Bool, until href: String) {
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

    private func assertNoBlankPage(after mark: Int, file: StaticString = #filePath, line: UInt = #line) {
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
