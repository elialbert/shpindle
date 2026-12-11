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
    private func squashed(_ text: String) -> String {
        text.filter { !$0.isWhitespace && $0 != "\u{00AD}" }
    }

    func testTeammateQuoteAcrossInlineElementsHighlightsTheRightText() throws {
        launchEnvironment["VREADER_RENDER_TEAMMATES"] = "1"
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
}
