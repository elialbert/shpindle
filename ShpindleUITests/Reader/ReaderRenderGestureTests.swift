// Purpose: Task 0051 — touches on decorated pages must not break the reader.
// After each gesture over a highlight, ink, a link or plain text, a tap still
// toggles the HUD and taps still turn pages. Guards task 0049, where a touch
// lifting over a highlight left the reader deaf to taps. Task 0060: a tap on or
// beside a link follows it without turning the page.
//
// @coordinates-with: ReaderRenderTestCase.swift, ReaderTapObserver.swift

import XCTest

@MainActor
final class ReaderRenderGestureTests: ReaderRenderTestCase {

    /// One launch, walking forward through the decorated pages: the plan has a
    /// five minute budget and every extra launch costs half a minute of it.
    func testGesturesOverDecoratedPages() throws {
        launch(position: "ink")
        openBook()
        assertNoVerticalScroll()

        // The seeded strokes run across the middle of the page.
        XCTAssertTrue(try currentPage().holds(0.30), "on the ink page")
        exerciseGestures(on: "ink", aim: middle)

        try turnForward(to: 0.55)
        exerciseGestures(
            on: "highlight", aim: try XCTUnwrap(touchPoints()?.highlight),
            dragFrom: try XCTUnwrap(touchPoints()?.drag)
        )

        try turnForward(to: 0.62)
        XCTAssertNil(touchPoints()?.highlight, "a page without highlights")
        XCTAssertNil(touchPoints()?.link, "a page without links")
        exerciseGestures(on: "plain text", aim: middle)

        // Last: the closing tap follows the link out of the chapter.
        try turnForward(to: 0.70)
        exerciseGestures(on: "link", aim: try XCTUnwrap(touchPoints()?.link))
    }

    /// Task 0244: a tap within 10 pt of the screen edge is a grip and turns nothing;
    /// a tap 30 pt in turns the page.
    func testTapInTheEdgeStripDoesNotTurnThePage() throws {
        launch(position: "plain")
        openBook()
        turnForward("to have a page behind")
        let from = try currentPage()
        let back = app.buttons[AccessibilityID.readerBackButton]
        for (edge, x) in [("left", 2.0), ("right", screen.width - 2)] {
            let before = events().filter { $0.event == "tapIgnored" }.count
            let mark = events().count
            point(x, screen.height / 2).tap()
            // The recorded ignored-tap event says the tap was handled; then nothing moved.
            waitForEvents(after: 0, "the \(edge) edge tap is ignored") {
                $0.filter { $0.event == "tapIgnored" }.count > before
            }
            let after = events().dropFirst(mark)
            XCTAssertTrue(after.compactMap(\.shownPage).allSatisfy { $0.page == from.page }, "\(edge) edge tap turned the page")
            XCTAssertFalse(back.exists && back.isHittable, "\(edge) edge tap showed the HUD")
        }
        // Nothing moved: the next tap in from the edge is the first turn, back one page.
        let mark = events().count
        point(30, screen.height / 2).tap()
        waitForEvents(after: mark, "a tap 30 pt in turns the page back", timeout: 30) {
            $0.compactMap(\.shownPage).last.map { $0.page == from.page - 1 } == true
        }
    }

    /// Task 0250: a tap delivered while the app is not active neither turns the page nor
    /// shows the HUD; after returning to the app, taps turn pages again. The app is made
    /// to report `.inactive` until it has been backgrounded (`installInactiveTapHook`).
    func testTapWhileInactiveDoesNothingAndTurnsAgainAfterReturning() throws {
        extraLaunchArguments = ["--taps-inactive-until-backgrounded"]
        launch(position: "plain")
        openBook()
        let from = try currentPage()
        let back = app.buttons[AccessibilityID.readerBackButton]
        for (name, x) in [("next", screen.width - 30), ("centre", screen.width / 2)] {
            let before = events().filter { $0.event == "tapIgnored" }.count
            let mark = events().count
            point(x, screen.height / 2).tap()
            waitForEvents(after: 0, "the \(name) tap is ignored") {
                $0.filter { $0.event == "tapIgnored" }.count > before
            }
            let after = events().dropFirst(mark)
            XCTAssertTrue(after.compactMap(\.shownPage).allSatisfy { $0.page == from.page }, "\(name) tap turned the page")
            XCTAssertFalse(back.exists && back.isHittable, "\(name) tap showed the HUD")
        }

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 30))
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))

        // Nothing moved: this is the first turn, forward one page.
        let mark = events().count
        point(screen.width - 30, screen.height / 2).tap()
        waitForEvents(after: mark, "a tap turns the page once active again", timeout: 30) {
            $0.compactMap(\.shownPage).last.map { $0.page == from.page + 1 } == true
        }
    }

    /// Task 0060. WebKit gives a link the click of a finger just beside it,
    /// while the page reports a plain touch there: that tap used to turn the
    /// page and follow the link. The fixture link reaches into both edge zones.
    func testEdgeTapOnALinkNeverAlsoTurnsThePage() throws {
        // Font size 20 is also where the page was 1/3 pt taller than its view.
        launch(position: "link", fontSize: 20)
        openBook()
        assertNoVerticalScroll()
        let (link, edges) = try linkOnPage()
        XCTAssertGreaterThan(edges[1], screen.width * 2 / 3, "the link reaches the next-page zone")
        XCTAssertLessThan(edges[0], screen.width / 3, "the link reaches the previous-page zone")
        let besideLink = point(edges[1] + 2, link[1])

        // With the HUD up, a link tap only puts the HUD away.
        let back = app.buttons[AccessibilityID.readerBackButton]
        let page = try currentPage()
        blankPoint().tap()
        XCTAssertTrue(back.waitForExistence(timeout: 10), "the HUD")
        var mark = events().count
        besideLink.tap()
        XCTAssertTrue(back.waitForDisappearance(timeout: 10), "the link tap hides the HUD")
        XCTAssertEqual(events().dropFirst(mark).compactMap(\.shownPage).filter { $0 != page }, [])

        // Near the link, but not near enough for WebKit: still a page turn.
        mark = events().count
        point(edges[1] + 14, link[1]).tap()
        waitForEvents(after: mark, "the next page") {
            $0.compactMap(\.shownPage).last.map { $0.page == page.page + 1 } == true
        }
        turnBack("back to the link")

        mark = events().count
        besideLink.tap()
        assertOnlyTheLinkWasFollowed(after: mark)

        // On the link itself, in the previous-page zone.
        app.terminate()
        launch(position: "link", fontSize: 20)
        openBook()
        mark = events().count
        point(try linkOnPage().edges[0] + 10, link[1]).tap()
        assertOnlyTheLinkWasFollowed(after: mark)
    }

    // MARK: - Helpers

    private func linkOnPage() throws -> (centre: [Double], edges: [Double]) {
        // The recorder reports the touch points a beat after the page shows.
        _ = waitForEvents(after: 0, "the link's touch points") { _ in
            touchPoints()?.link != nil && touchPoints()?.linkEdges != nil
        }
        return (try XCTUnwrap(touchPoints()?.link), try XCTUnwrap(touchPoints()?.linkEdges))
    }

    /// No page but the link's target may appear: a turn would show a neighbour.
    private func assertOnlyTheLinkWasFollowed(after mark: Int) {
        let lines = waitForEvents(after: mark, "the link to be followed") {
            $0.last?.event == "settled" && $0.contains { $0.shownPage?.href == "appendix.xhtml" }
        }
        let pages = lines.compactMap(\.shownPage)
        XCTAssertEqual(
            pages.filter { $0.href != "appendix.xhtml" && $0 != pages.first }, [],
            "the tap also turned the page"
        )
        XCTAssertEqual(pages.last?.page, 0, "the start of the link's target")
    }

    private var middle: [Double] { [screen.width / 2, screen.height / 2] }

    private func turnForward(to progression: Double) throws {
        while try !currentPage().holds(progression) {
            turnForward("on the way to \(progression)")
        }
    }

    /// The drag runs straight up or down, so it turns no page. Since task 0249 the page's pan
    /// takes it like a sideways one, which cancels the web view's touch before the finger lifts
    /// over the target; the reader must respond afterwards all the same.
    private func exerciseGestures(on target: String, aim: [Double], dragFrom: [Double]? = nil) {
        let spot = point(aim[0], aim[1])
        let start = dragFrom ?? [aim[0], aim[1] + 60]

        // Drags first: a tap on a link target would leave the page.
        point(start[0], start[1]).press(forDuration: 0.05, thenDragTo: spot)
        assertReaderResponds(after: "a drag that lifted over the \(target)", andTurnsBack: false)

        // The reader is now a page on; flick back onto the target.
        point(max(10, aim[0] - 150), aim[1]).press(
            forDuration: 0.01, thenDragTo: spot, withVelocity: .fast, thenHoldForDuration: 0
        )
        assertReaderResponds(after: "a flick back onto the \(target)")

        spot.press(forDuration: 1.3)
        waitForHighlightCard(target)
        assertReaderResponds(after: "a long press on the \(target)", clearOf: aim)

        spot.tap()
        waitForHighlightCard(target)
        assertReaderResponds(after: "a tap on the \(target)")
    }

    /// Gives the card time to come up, so that it is not still on its way when
    /// the next tap lands.
    private func waitForHighlightCard(_ target: String) {
        guard target == "highlight" else { return }
        _ = app.buttons["highlightPopoverClose"].waitForExistence(timeout: 5)
    }

    /// `clearOf`: where a long press may have selected a word. A tap on the selected word
    /// leaves the selection up, so tap below it (its menu is above).
    private func assertReaderResponds(
        after gesture: String, andTurnsBack: Bool = true, clearOf selected: [Double]? = nil
    ) {
        closeHighlightCard()
        let back = app.buttons[AccessibilityID.readerBackButton]
        var spot = blankPoint()
        if let selected, abs(spot.screenPoint.y - selected[1]) < 40 {
            spot = point(spot.screenPoint.x, min(selected[1] + 150, screen.height - 120))
        }
        spot.tap()
        // One tap is enough unless the gesture left a text selection to
        // dismiss first.
        // Existence, not hittability: asking the latter of a HUD still sliding in
        // can fail the test.
        if !back.waitForExistence(timeout: 3) {
            XCTAssertTrue(
                showReaderHUD(in: app, at: offset(of: spot), timeout: 20),
                "a tap should show the HUD after \(gesture)"
            )
        }
        spot.tap()
        XCTAssertTrue(
            back.waitForDisappearance(timeout: 10),
            "a tap should hide the HUD after \(gesture)"
        )
        turnForward("after \(gesture)")
        if andTurnsBack { turnBack("after \(gesture)") }
    }

    /// A tap or long press on a highlight opens its card, which covers the
    /// middle of the page.
    private func closeHighlightCard() {
        let close = app.buttons["highlightPopoverClose"]
        guard close.exists else { return }
        close.tap()
        XCTAssertTrue(close.waitForDisappearance(timeout: 10), "the highlight card should close")
    }

    private func offset(of coordinate: XCUICoordinate) -> CGVector {
        let location = coordinate.screenPoint
        return CGVector(dx: location.x / screen.width, dy: location.y / screen.height)
    }
}
