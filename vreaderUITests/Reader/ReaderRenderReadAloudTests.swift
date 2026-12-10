// Purpose: Task 0126 — read aloud opened at a later page must start reading
// there and leave the reader on that page. It used to start at offset 0 (EPUB
// positions carry no UTF-16 offset) and the follow-along then moved the reader
// to page 1 of the book.
//
// Key decisions:
// - `--tts-test-mode` swaps in the mock synthesizer, which reports spoken ranges
//   on a fixed timeline without audio.
// - The app's render recorder logs `tts` lines (start offset and text length,
//   then each spoken offset); the test waits on them, never sleeps.
//
// @coordinates-with: ReaderRenderRecorder.swift (readAloud),
//   ReadiumEPUBHost+TTSFollow.swift, ReaderContainerView+Sheets.swift

import XCTest

final class ReaderRenderReadAloudTests: ReaderRenderTestCase {
    /// The fixture's saved position for `plain`, most of the way through the
    /// long first chapter (which is most of the book's text).
    private static let savedProgression = 0.85

    func testReadAloudStartsOnTheShownPageAndDoesNotJumpBack() throws {
        extraLaunchArguments = ["--tts-test-mode"]
        launch(position: "plain")
        openBook()
        let shown = try currentPage()
        XCTAssertEqual(shown.href, Self.chapter)
        XCTAssertTrue(shown.holds(Self.savedProgression), "opened on \(shown)")

        let mark = events().count
        startReadAloud()
        let started = waitForEvents(after: mark, "read aloud to start and speak") {
            $0.filter { $0.event == "tts" && $0.name == "spoken" }.count >= 8
        }
        let start = try XCTUnwrap(started.first { $0.event == "tts" && $0.name == "start" })
        let offset = try XCTUnwrap(start.offset)
        let length = try XCTUnwrap(start.length)
        XCTAssertGreaterThan(
            Double(offset) / Double(length), 0.6,
            "read aloud started at \(offset) of \(length), not on the page shown")
        for spoken in started where spoken.event == "tts" && spoken.name == "spoken" {
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(spoken.offset), offset)
        }
        for page in started.compactMap(\.shownPage) where page.href == Self.chapter {
            XCTAssertGreaterThanOrEqual(page.page, shown.page, "read aloud moved the reader back to \(page)")
        }
        XCTAssertEqual(try currentPage(), shown, "starting read aloud moved the reader")
    }

    /// More (⋯) → Read aloud. The row is queried by label: the popover's own
    /// identifier hides the row's.
    private func startReadAloud(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(showReaderHUD(in: app, at: blankOffset()), "HUD", file: file, line: line)
        let more = app.buttons["readerMoreButton"]
        XCTAssertTrue(more.waitForHittable(timeout: 15), "More button", file: file, line: line)
        more.tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] 'Read aloud'")).firstMatch
        XCTAssertTrue(row.waitForHittable(timeout: 12), "Read aloud row", file: file, line: line)
        row.tap()
    }
}
