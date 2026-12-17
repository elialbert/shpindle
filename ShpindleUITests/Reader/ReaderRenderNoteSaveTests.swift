// Purpose: Task 0228. Saving a note leaves the reader on its page. In prod a
// backward swipe began on the page in the same instant as the note sheet's Save:
// the sheet, sliding away, let the touch through to the reader, which turned the
// page back. A swipe that lands while the sheet is still going away is dropped;
// one after it has gone turns the page as usual.
//
// Key decisions:
// - `SHPINDLE_RENDER_SLOW_SHEETS` (DEBUG) slows the app's animations while the
//   note sheet is up, and XCUITest's wait for animations is off around Save, so
//   the swipe reliably lands mid-dismissal (unslowed, XCUITest's own latency
//   outlasts the dismissal).
// - The swipe runs across the page above the sheet, where the reader shows.
//
// @coordinates-with: ReaderRenderTestCase.swift, ReadiumEPUBHost+Annotations.swift,
//   ReadiumEPUBHost+Navigation.swift, ReaderPresentationGate.swift

import XCTest

@MainActor
final class ReaderRenderNoteSaveTests: ReaderRenderTestCase {

    func testASwipeWhileTheNoteSheetGoesAwayKeepsThePage() throws {
        launchEnvironment["SHPINDLE_RENDER_SLOW_SHEETS"] = "10"
        launch(position: "plain")
        openBook()
        turnForward("so that there is a page to go back to")
        let start = try currentPage()

        let note = app.buttons["Note"]
        for y in [0.3, 0.4, 0.5, 0.6] {
            point(screen.width * 0.4, screen.height * y).press(forDuration: 1.3)
            if note.waitForExistence(timeout: 5) { break }
        }
        XCTAssertTrue(note.waitForHittable(timeout: 5), "Note in the selection card")
        note.tap()
        let editor = app.descendants(matching: .any)["addNoteTextEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10), "the note sheet")
        editor.typeText("a note")
        let save = app.buttons["addNoteSave"]
        XCTAssertTrue(save.waitForHittable(timeout: 10), "Save")

        var mark = events().count
        app.setValue(false, forKey: "idleAnimationWaitEnabled")
        save.tap()
        swipeBack()
        let sheetStillGoing = editor.exists
        app.setValue(true, forKey: "idleAnimationWaitEnabled")
        XCTAssertTrue(sheetStillGoing, "the swipe landed while the sheet was still going away")
        XCTAssertTrue(editor.waitForNonExistence(timeout: 30), "the sheet goes away")
        waitForSettled(after: mark)
        XCTAssertEqual(try currentPage(), start, "saving the note keeps the page")

        mark = events().count
        swipeBack()
        waitForEvents(after: mark, "a swipe back once the sheet has gone", timeout: 30) {
            $0.compactMap(\.shownPage).last.map { $0.page == start.page - 1 } == true
        }
    }

    private func swipeBack() {
        let y = screen.height * 0.2
        point(screen.width * 0.2, y).press(
            forDuration: 0.01, thenDragTo: point(screen.width * 0.8, y),
            withVelocity: .fast, thenHoldForDuration: 0)
    }
}
