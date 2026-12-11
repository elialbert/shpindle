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
        // The page's first text came from measuring the page (the first word on
        // the page), not Readium's whole first block.
        let anchor = try XCTUnwrap(started.first { $0.event == "tts" && $0.name == "anchor" })
        XCTAssertEqual(anchor.source, "page")
        XCTAssertEqual(anchor.check, true, "read aloud did not start at the first words on the page: \(anchor.detail ?? "")")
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

    /// Task 0133: on the phone the audio started at the right words but the page
    /// moved elsewhere, then moved back on Stop. The control bar shrank the page,
    /// so Readium re-paginated the chapter. Until the speech reaches the end of
    /// the page, the page on screen (index and page count) must not change.
    func testStartingReadAloudLeavesThePageWhereItIs() throws {
        extraLaunchArguments = ["--tts-test-mode"]
        launch(position: "plain")
        openBook()
        let shown = try currentPage()

        let mark = events().count
        startReadAloud()
        let started = waitForEvents(after: mark, "read aloud to speak a few words") {
            $0.filter { $0.event == "tts" && $0.name == "spoken" }.count >= 4
        }
        let beforeTurn = started.prefix { !($0.event == "tts" && $0.name == "follow") }
        for page in beforeTurn.compactMap(\.shownPage) {
            XCTAssertEqual(page, shown, "starting read aloud moved the page")
        }
        let underlined = waitForEvents(after: mark, "the spoken words to be underlined") {
            $0.contains { $0.event == "tts" && $0.name == "underline" }
        }
        let underline = try XCTUnwrap(underlined.first { $0.event == "tts" && $0.name == "underline" })
        XCTAssertEqual(underline.check, true, "the underline is not on the page: \(underline.detail ?? "")")
    }

    /// Task 0133: Stop leaves the page where reading reached; it does not
    /// return to where reading started (and does not re-paginate).
    func testStopLeavesThePageWhereReadingReached() throws {
        extraLaunchArguments = ["--tts-test-mode"]
        launch(position: "plain")
        openBook()

        let mark = events().count
        startReadAloud()
        waitForEvents(after: mark, "read aloud to speak a few words") {
            $0.filter { $0.event == "tts" && $0.name == "spoken" }.count >= 4
        }
        let reading = try currentPage()
        let stop = app.buttons["ttsStopButton"]
        XCTAssertTrue(stop.waitForHittable(timeout: 10), "Stop button")
        let stopMark = events().count
        stop.tap()
        let after = waitForEvents(after: stopMark, "the reader to settle after Stop") {
            $0.contains { $0.event == "tts" && $0.name == "stopped" }
                && $0.last?.event == "settled"
        }
        for page in after.compactMap(\.shownPage) {
            XCTAssertEqual(page, reading, "Stop moved the page")
        }
        let cleared = try XCTUnwrap(after.last { $0.event == "tts" && $0.name == "stopped" })
        XCTAssertEqual(cleared.check, true, "the underline is still drawn after Stop")
    }

    /// Review r2: the follow-along must land on the page that shows the spoken
    /// words. In the uneven book a page-tall plate follows each of the first 30
    /// lines, so most of the rendered chapter is plates and the text-length
    /// fraction of later text points back into them: navigating by it moved the
    /// reader backwards, onto a plate.
    func testFollowAlongLandsOnTheSpokenTextWithUnevenLayout() throws {
        extraLaunchArguments = ["--tts-test-mode", "--render-book=uneven"]
        launch(position: "uneven")
        openBook()
        let shown = try currentPage()
        XCTAssertEqual(shown.href, Self.chapter)

        let mark = events().count
        startReadAloud()
        let events = waitForEvents(after: mark, "read aloud to follow the speech", timeout: 120) {
            $0.contains { $0.event == "tts" && $0.name == "followed" }
        }
        let anchor = try XCTUnwrap(events.first { $0.event == "tts" && $0.name == "anchor" })
        XCTAssertEqual(anchor.check, true, "read aloud did not start at the first words on the page: \(anchor.detail ?? "")")
        let followed = try XCTUnwrap(events.first { $0.event == "tts" && $0.name == "followed" })
        XCTAssertEqual(followed.check, true, "the follow-along page does not show the spoken words")
        XCTAssertEqual(followed.source, "text", "the spoken text could not be placed on the page")
        // Never an earlier page (see the first test for the relayout rule).
        let after = waitForEvents(after: mark, "the follow-along page to settle") { lines in
            guard let followedAt = lines.firstIndex(where: { $0.event == "tts" && $0.name == "followed" })
            else { return false }
            return lines[followedAt...].contains { $0.event == "settled" }
        }
        for page in after.compactMap(\.shownPage) where page.href == Self.chapter {
            XCTAssertTrue(
                page.page >= shown.page || reachesSavedPosition(page),
                "read aloud moved the reader back to \(page)")
        }
    }

    /// Review r2: in right-to-left text the first words on the page are at the
    /// top right. A left-to-right scan started at the end of the first line.
    func testRightToLeftBookStartsAtTheFirstWordsOnThePage() throws {
        extraLaunchArguments = ["--tts-test-mode", "--render-book=rtl"]
        launch(position: "rtl")
        openBook()

        let mark = events().count
        startReadAloud()
        let events = waitForEvents(after: mark, "read aloud to start") {
            $0.contains { $0.event == "tts" && $0.name == "start" }
        }
        let anchor = try XCTUnwrap(events.first { $0.event == "tts" && $0.name == "anchor" })
        XCTAssertEqual(anchor.source, "page")
        XCTAssertEqual(anchor.check, true, "read aloud did not start at the first words on the rtl page: \(anchor.detail ?? "")")
        let start = try XCTUnwrap(events.first { $0.event == "tts" && $0.name == "start" })
        let fraction = Double(try XCTUnwrap(start.offset)) / Double(try XCTUnwrap(start.length))
        XCTAssertGreaterThan(fraction, 0.3, "read aloud started at \(fraction), not on the page shown")
    }

    /// Whether `page` shows text at or after the saved position (its end is past
    /// it, less Readium's rounding). Both books save 0.85. An earlier page fails.
    private func reachesSavedPosition(_ page: RenderPage) -> Bool {
        page.href == Self.chapter
            && Double(page.page + 1) / Double(page.pages) > Self.savedProgression - 0.002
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
