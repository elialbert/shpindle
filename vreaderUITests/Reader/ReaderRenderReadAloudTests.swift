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
        // The page's first text came from the caret hit-test (the first word on
        // the page), not Readium's whole first block.
        let anchor = try XCTUnwrap(started.first { $0.event == "tts" && $0.name == "anchor" })
        XCTAssertEqual(anchor.source, "caret")
        let start = try XCTUnwrap(started.first { $0.event == "tts" && $0.name == "start" })
        let offset = try XCTUnwrap(start.offset)
        let length = try XCTUnwrap(start.length)
        XCTAssertGreaterThan(
            Double(offset) / Double(length), 0.6,
            "read aloud started at \(offset) of \(length), not on the page shown")
        for spoken in started where spoken.event == "tts" && spoken.name == "spoken" {
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(spoken.offset), offset)
        }
        // The control bar coming up re-paginates the chapter (e.g. 18 → 20 pages
        // on an iPhone 17 Pro). For a frame the old page index shows, then the
        // reader re-places the same text. So a page passes if it keeps the index
        // it opened on or shows the saved position; page 1 passes neither.
        for page in started.compactMap(\.shownPage) where page.href == Self.chapter {
            XCTAssertTrue(
                page.page >= shown.page || reachesSavedPosition(page),
                "read aloud moved the reader back to \(page)")
        }
        let settled = waitForEvents(after: mark, "the page to settle on the saved position") {
            $0.compactMap(\.shownPage).last.map(reachesSavedPosition) == true
        }
        let now = try XCTUnwrap(settled.compactMap(\.shownPage).last)
        XCTAssertEqual(now.href, shown.href, "starting read aloud moved the reader to \(now)")
    }

    /// Whether `page` shows text at or after the saved position (its end is past
    /// it, less a rounding margin). Page 1 of the chapter fails this by far.
    private func reachesSavedPosition(_ page: RenderPage) -> Bool {
        page.href == Self.chapter
            && Double(page.page + 1) / Double(page.pages) > Self.savedProgression - 0.02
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
