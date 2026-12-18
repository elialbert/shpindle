// Purpose: Task 0135. A teammate's quote that spans inline elements (`<em>`,
// `<a>`, `<span>`, a soft hyphen, a source line break, a `<br/>`) is anchored
// by Readium against the real chapter HTML and highlights exactly that text.
// The locator is unit-tested on plain strings only; this opens the real EPUB.
//
// Key decisions:
// - The app paints fixed quotes (`--render-teammate-quotes`, DEBUG) and the
//   recorder reports the page text under each teammate highlight's boxes.
// - Spaces and soft hyphens are dropped on both sides before comparing: the
//   claim is which characters are covered, not how whitespace is collapsed.
//
// @coordinates-with: TestSeeder+ReaderRender.swift, ReaderRenderRecorder.swift,
//   ReadiumDecorationHighlightAdapter+Teammates.swift

import XCTest

final class ReaderRenderTeammateQuoteTests: ReaderRenderTestCase {
    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir + "/0229-\(name).png"))
    }

    private func squashed(_ text: String) -> String {
        text.filter { !$0.isWhitespace && $0 != "\u{00AD}" }
    }

    func testTeammateQuoteAcrossInlineElementsHighlightsTheRightText() throws {
        launchEnvironment["SHPINDLE_RENDER_TEAMMATES"] = "1"
        extraLaunchArguments = ["--render-book=inline", "--render-teammate-quotes"]
        launch(position: "inline")
        openBook()

        let expected = [
            "The lighthouse keeper counts the tidemarks each evening",
            "checks the rope and the lantern before dusk",
        ].map(squashed)
        let mark = 0
        let line = waitForEvents(after: mark, "both teammate quotes to be highlighted") { lines in
            lines.last { $0.event == "teammates" }?.texts?.count == expected.count
                && lines.last { $0.event == "teammates" }?.texts?.allSatisfy { !$0.isEmpty } == true
        }.last { $0.event == "teammates" }
        XCTAssertEqual(line?.texts, expected, "the highlights cover exactly the quoted text")
    }

    /// Task 0229: badges sit in the left page margin, level with the highlight's first
    /// line: none over text, none clipped by the page edge, whether the highlight
    /// starts mid-line (the lighthouse quote) or on the page's first line (the heading).
    func testBadgesSitInTheMarginClearOfTextAndInsideThePage() throws {
        launchEnvironment["SHPINDLE_RENDER_TEAMMATES"] = "1"
        extraLaunchArguments = ["--render-book=inline", "--render-teammate-quotes", "--render-teammate-first-line"]
        launch(position: "inline")
        openBook()

        let probe = waitForEvents(after: 0, "three badges to be placed") { lines in
            lines.last { $0.event == "teammates" }?.badgesClear?.count == 3
        }
        XCTAssertEqual(probe.last { $0.event == "teammates" }?.badgesClear, [true, true, true],
                       "every badge is inside the page and covers no text")
        shot("04-badges-in-margin")
    }

    /// Task 0229: two separate highlights on one line put their badges at the same
    /// margin spot; they are moved apart so each stays visible and tappable.
    func testBadgesOfSeparateHighlightsOnOneLineDoNotOverlap() throws {
        launchEnvironment["SHPINDLE_RENDER_TEAMMATES"] = "1"
        extraLaunchArguments = ["--render-book=inline", "--render-teammate-quotes", "--render-teammate-same-line"]
        launch(position: "inline")
        openBook()

        let probe = waitForEvents(after: 0, "four badges drawn apart") { lines in
            let last = lines.last { $0.event == "teammates" }
            return last?.badges?.count == 4 && last?.badgesApart == true
        }
        let last = probe.last { $0.event == "teammates" }
        XCTAssertEqual(last?.badgesClear, [true, true, true, true], "still in the margin, clear of text")
        XCTAssertEqual(last?.badges, [true, true, true, true], "every badge is the top-most thing at its spot")
        shot("05-same-line-badges")
    }

    /// Task 0164: the teammate's highlight sits exactly under yours. Its badge is
    /// still the top-most thing at its spot, and a tap on the shared text lists both.
    func testFullyCoveredTeammateShowsBothInOverlapPopover() throws {
        launchEnvironment["SHPINDLE_RENDER_TEAMMATES"] = "1"
        extraLaunchArguments = ["--render-book=inline", "--render-teammate-quotes", "--render-teammate-cover"]
        launch(position: "inline")
        openBook()

        let probe = waitForEvents(after: 0, "teammate highlights and badges to be drawn") { lines in
            let last = lines.last { $0.event == "teammates" }
            return last?.badges?.isEmpty == false && lines.contains { $0.event == "decorations" && $0.highlight != nil }
        }
        XCTAssertEqual(probe.last { $0.event == "teammates" }?.badges?.first, true,
                       "the covered teammate's badge is not hidden under your highlight")

        let aim = try XCTUnwrap(touchPoints()?.highlight)
        point(aim[0], aim[1]).tap()

        let list = app.descendants(matching: .any)["annotationOverlapList"]
        XCTAssertTrue(list.waitForExistence(timeout: 10), "the overlap popover opens")
        let rows = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'annotationOverlapRow-'"))
        XCTAssertEqual(rows.count, 2, "yours and the teammate's are both listed")

        let teammateRow = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == 'annotationOverlapRow-team:inline-1'")).firstMatch
        XCTAssertTrue(teammateRow.exists, "the teammate's entry is listed")
        teammateRow.tap()
        XCTAssertTrue(app.descendants(matching: .any)["teammateAnnotationNote"].waitForExistence(timeout: 10),
                      "the teammate's note opens read-only")
    }

    /// Task 0166: what a tap lists is what is drawn under it. The sentence appears
    /// twice; you highlighted both copies, a teammate only the second. A tap on the
    /// first copy is yours alone; on the second it lists both. A 3-character
    /// overlap ("low") lists both; the rest of your highlight ("dog") does not.
    func testOverlapListIsWhatIsUnderTheTap() throws {
        launchEnvironment["SHPINDLE_RENDER_TEAMMATES"] = "1"
        launchEnvironment["SHPINDLE_RENDER_AIMS"] = "rings|low|dog"
        extraLaunchArguments = ["--render-book=repeat", "--render-teammate-quotes"]
        launch(position: "repeat")
        openBook()

        let ready = waitForEvents(after: 0, "both copies, the overlap and every highlight drawn") { lines in
            let teammates = lines.last { $0.event == "teammates" }?.texts
            let aims = lines.last { $0.event == "aims" }?.aims
            return teammates?.count == 2 && teammates?.allSatisfy { !$0.isEmpty } == true
                && (lines.last { $0.event == "decorations" }?.drawn ?? 0) >= 3
                && aims?["rings"]?.count == 2 && aims?["low"]?.count == 1 && aims?["dog"]?.count == 1
        }
        let aims = try XCTUnwrap(ready.last { $0.event == "aims" }?.aims)
        let firstCopy = try XCTUnwrap(aims["rings"]?.first)
        let secondCopy = try XCTUnwrap(aims["rings"]?.last)
        let shared = try XCTUnwrap(aims["low"]?.first)
        let yoursOnly = try XCTUnwrap(aims["dog"]?.first)

        assertOnlyYourCard(at: firstCopy, "the copy nobody else highlighted")
        assertOverlapList(at: secondCopy, lists: "team:repeat-shared", "the shared copy")
        assertOverlapList(at: shared, lists: "team:repeat-short", "a 3-character overlap")
        assertOnlyYourCard(at: yoursOnly, "your text outside the short overlap")
    }

    private var overlapRows: XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'annotationOverlapRow-'"))
    }

    private func assertOnlyYourCard(at aim: [Double], _ what: String) {
        point(aim[0], aim[1]).tap()
        let close = app.buttons["highlightPopoverClose"]
        XCTAssertTrue(close.waitForExistence(timeout: 10), "a tap on \(what) opens your highlight's card")
        XCTAssertFalse(app.descendants(matching: .any)["annotationOverlapList"].exists,
                       "a tap on \(what) lists nobody else")
        close.tap()
        XCTAssertTrue(close.waitForDisappearance(timeout: 10), "the card closes")
    }

    private func assertOverlapList(at aim: [Double], lists teammateRow: String, _ what: String) {
        point(aim[0], aim[1]).tap()
        let list = app.descendants(matching: .any)["annotationOverlapList"]
        XCTAssertTrue(list.waitForExistence(timeout: 10), "a tap on \(what) opens the overlap list")
        XCTAssertEqual(overlapRows.count, 2, "\(what): yours and the teammate's")
        XCTAssertTrue(app.descendants(matching: .any)["annotationOverlapRow-\(teammateRow)"].exists,
                      "\(what): the teammate's entry is listed")
        // Your row closes the list and opens your card; close that too.
        let yours = overlapRows.matching(NSPredicate(format: "identifier BEGINSWITH 'annotationOverlapRow-own:'")).firstMatch
        XCTAssertTrue(yours.exists, "\(what): your entry is listed")
        yours.tap()
        XCTAssertTrue(list.waitForDisappearance(timeout: 10), "the list closes")
        let close = app.buttons["highlightPopoverClose"]
        if close.waitForExistence(timeout: 10) {
            close.tap()
            XCTAssertTrue(close.waitForDisappearance(timeout: 10), "the card closes")
        }
    }
}

