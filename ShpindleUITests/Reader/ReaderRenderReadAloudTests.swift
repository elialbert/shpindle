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
        // A page passes if it keeps the index it opened on or shows the saved
        // position; page 1 passes neither. (Task 0133: the control bar no
        // longer re-paginates; see testStartingReadAloudLeavesThePageWhereItIs.)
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

    /// Task 0133: when the speech reaches the next page, the follow-along turns
    /// one page (a plain page turn) and the underline is on the new page.
    func testFollowAlongTurnsOnePageWhenTheSpeechLeavesIt() throws {
        extraLaunchArguments = ["--tts-test-mode"]
        launch(position: "plain")
        openBook()
        let shown = try currentPage()

        let mark = events().count
        startReadAloud()
        let events = waitForEvents(after: mark, "the follow-along to turn the page", timeout: 120) {
            $0.contains { $0.event == "tts" && $0.name == "followed" }
        }
        let follow = try XCTUnwrap(events.first { $0.event == "tts" && $0.name == "follow" })
        XCTAssertEqual(follow.source, "turnForward", "the first move was not a page turn")
        XCTAssertEqual(follow.check, true, "the page did not turn")
        let followed = try XCTUnwrap(events.first { $0.event == "tts" && $0.name == "followed" })
        XCTAssertEqual(followed.check, true, "the turned-to page does not show the spoken words")
        XCTAssertEqual(try currentPage(), RenderPage(href: shown.href, page: shown.page + 1, pages: shown.pages))
        // Review r2: speech that reached the lines under the bar tucked the bar
        // away on that page (no early turn), and the spoken word then showed.
        let beforeTurn = events.prefix { !($0.event == "tts" && $0.name == "follow") }
        if beforeTurn.contains(where: { $0.event == "tts" && $0.name == "barCollapsed" }) {
            let uncovered = beforeTurn.first { $0.event == "tts" && $0.name == "uncovered" }
            XCTAssertNotEqual(uncovered?.check, false, "the covered word was not visible after the bar collapsed")
        }
        let turnedAt = try XCTUnwrap(events.firstIndex { $0.event == "tts" && $0.name == "follow" })
        let underlined = waitForEvents(after: mark + turnedAt, "the next sentence to be underlined") {
            $0.contains { $0.event == "tts" && $0.name == "underline" }
        }
        let underline = try XCTUnwrap(underlined.first { $0.event == "tts" && $0.name == "underline" })
        XCTAssertEqual(underline.check, true, "the underline is not on the new page: \(underline.detail ?? "")")
    }

    /// Task 0133: Stop leaves the page where reading reached (after the
    /// follow-along has turned away from the start); it does not return to
    /// where reading started (and does not re-paginate).
    func testStopLeavesThePageWhereReadingReached() throws {
        extraLaunchArguments = ["--tts-test-mode"]
        launch(position: "plain")
        openBook()
        let origin = try currentPage()

        let mark = events().count
        startReadAloud()
        // Review r3: reading must have left the page it started on.
        let moved = waitForEvents(after: mark, "the follow-along to turn the page", timeout: 120) {
            $0.contains { $0.event == "tts" && $0.name == "follow" && $0.check == true }
        }
        XCTAssertTrue(moved.contains { $0.event == "tts" && $0.name == "follow" && $0.check == true })
        waitForEvents(after: mark, "the page to leave where reading started") {
            $0.compactMap(\.shownPage).last.map { $0 != origin } == true
        }
        let reading = try currentPage()
        XCTAssertNotEqual(reading, origin, "reading never left the page it started on")
        // By label: the bar's own identifier hides the button's.
        let stop = app.buttons.matching(NSPredicate(format: "label == 'Stop reading'")).firstMatch
        XCTAssertTrue(stop.waitForHittable(timeout: 10), "Stop button")
        let stopMark = events().count
        stop.tap()
        // The `stopped` check polls the page until the underline is gone, by
        // which time a re-pagination would have shown.
        let after = waitForEvents(after: stopMark, "Stop to clear the underline") {
            $0.contains { $0.event == "tts" && $0.name == "stopped" }
        }
        XCTAssertEqual(try currentPage(), reading, "Stop moved the page")
        for page in after.compactMap(\.shownPage) {
            XCTAssertEqual(page, reading, "Stop moved the page")
            XCTAssertNotEqual(page, origin, "Stop returned to where reading started")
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
        // Task 0133: a page turn (or a catch-up to the placed words), never the
        // text-length progression.
        XCTAssertNotEqual(followed.source, "progression", "the spoken text could not be placed on the page")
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
        // Task 0214: failed once in a gate run (0.0, anchor check passed); the start
        // anchor line says whether the location named another chapter than the page.
        let startAnchor = events.first { $0.event == "tts" && $0.name == "startAnchor" }
        let anchorNote = "\(startAnchor?.source ?? "-") same chapter=\(startAnchor?.check.map { String($0) } ?? "-") "
            + (startAnchor?.detail ?? "-")
        XCTAssertGreaterThan(fraction, 0.3, "read aloud started at \(fraction), not on the page shown; start anchor: \(anchorNote)")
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
