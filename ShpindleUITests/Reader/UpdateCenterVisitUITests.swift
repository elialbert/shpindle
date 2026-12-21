// Purpose: Task 0247. A book opened from an Updates note is a visit: the saved place does not
// move, "Back to Updates" closes the book and brings the sheet back, closing the book ends the
// visit, and turning a few pages away from the note makes it reading again (the place saves).
//
// Key decisions:
// - Same harness as UpdateCenterDeepLinkUITests: the render book with the teammate quotes the
//   Updates row lists. The book is saved in its appendix (place A) and the notes are in chapter 1
//   (place B, behind A), so where a reopen lands says whether the visit moved the saved place.
//
// @coordinates-with: ReaderVisit.swift, TeammateAnnotationLinkOpener.swift, UpdateCenterDeepLinkUITests.swift

import XCTest

final class UpdateCenterVisitUITests: ReaderRenderTestCase {

    private func configure(extra: [String] = []) {
        launchEnvironment["SHPINDLE_RENDER_TEAMMATES"] = "1"
        extraLaunchArguments = ["--render-teammate-quotes",
                                "--shpindex-fixture", "--seed-update-center"] + extra
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Opens the Updates sheet, expands the teammate row, taps its first note and "Show in Book"
    /// in its conversation; waits for the card over the note's page, then puts the card away.
    private func visitANote(file: StaticString = #filePath, line: UInt = #line) {
        let bell = app.buttons["updatesBellButton"]
        XCTAssertTrue(bell.waitForHittable(timeout: 30), "the Updates bell", file: file, line: line)
        bell.tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Sara ·'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the teammate row", file: file, line: line)
        if !app.buttons["updatesTeamNote"].exists { row.tap() }
        let note = app.buttons.matching(identifier: "updatesTeamNote").firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 10), "a tappable note", file: file, line: line)
        note.tap()
        // Task 0248: the note opens its conversation in Updates; Show in Book is the way in.
        let show = app.buttons["updatesConversationShowInBook"]
        XCTAssertTrue(show.waitForHittable(timeout: 10), "the conversation offers the book", file: file, line: line)
        show.tap()
        let card = app.descendants(matching: .any)["annotationThread"]
        XCTAssertTrue(card.waitForExistence(timeout: 30), "the note card opens over the book", file: file, line: line)
        waitForEvents(after: 0, "the visit lands on the note's chapter", timeout: 30, file: file, line: line) {
            $0.last { $0.shownPage != nil }?.shownPage?.href == Self.chapter
        }
        card.swipeDown(velocity: .fast)
        XCTAssertTrue(card.waitForNonExistence(timeout: 10), "the card goes away", file: file, line: line)
    }

    /// Opens the book from the library and returns the chapter it lands on.
    private func reopenedChapter(file: StaticString = #filePath, line: UInt = #line) -> String? {
        let lines = openBook(file: file, line: line)
        return lines.last { $0.shownPage != nil }?.shownPage?.href
    }

    func testBackToUpdatesBringsTheSheetBackAndKeepsTheSavedPlace() {
        configure()
        launch(position: "appendix")
        visitANote()
        let back = app.buttons["readerVisitBackButton"]
        XCTAssertTrue(back.waitForHittable(timeout: 10), "the Back to Updates pill")
        XCTAssertEqual(back.label, "Back to Updates")
        // HUD hidden: in the strip below the readout, clear of the page's text.
        XCTAssertGreaterThan(back.frame.minY, screen.height * 0.9, "the pill sits below the text")
        shot("1-visit-pill")
        // PR #256 review: with the chrome up the button is in the top bar, level with Library.
        XCTAssertTrue(showReaderHUD(in: app, at: blankOffset()), "HUD")
        let library = app.buttons[AccessibilityID.readerBackButton]
        XCTAssertTrue(back.waitForHittable(timeout: 10), "Back to Updates in the top chrome")
        XCTAssertLessThan(abs(back.frame.midY - library.frame.midY), 8, "in the chrome bar, not under it")
        XCTAssertEqual(app.buttons.matching(identifier: "readerVisitBackButton").count, 1, "one button at a time")
        shot("1b-visit-chrome")
        back.tap()
        let show = app.buttons["updatesConversationShowInBook"]
        XCTAssertTrue(show.waitForExistence(timeout: 20), "the Updates sheet is back, on the note's conversation")
        shot("2-back-in-updates")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let note = app.buttons.matching(identifier: "updatesTeamNote").firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 10), "under it, the row the note came from is open")
        app.buttons["updatesDoneButton"].tap()
        XCTAssertTrue(app.buttons["updatesBellButton"].waitForHittable(timeout: 15), "the sheet closed")
        XCTAssertEqual(reopenedChapter(), "appendix.xhtml", "the book opens at the place saved before the visit")
    }

    func testClosingTheBookMidVisitKeepsTheSavedPlace() {
        configure()
        launch(position: "appendix")
        visitANote()
        closeBook()
        XCTAssertEqual(reopenedChapter(), "appendix.xhtml", "the visit did not move the saved place")
    }

    func testRelaunchAfterAVisitOpensAtTheSavedPlace() {
        configure()
        launch(position: "appendix")
        visitANote()
        // Background first (the save path that runs before iOS suspends), then a cold start.
        XCUIDevice.shared.press(.home)
        relaunch()
        XCTAssertEqual(reopenedChapter(), "appendix.xhtml", "a visit cut short by the system saved nothing")
    }

    func testTurningPagesAwayFromTheNoteMakesItReading() {
        configure(extra: ["--render-teammate-progression=0.1"])
        launch(position: "plain")
        visitANote()
        let back = app.buttons["readerVisitBackButton"]
        XCTAssertTrue(back.waitForExistence(timeout: 10), "the pill shows during the visit")
        let start = try? currentPage()
        for turn in 1...3 { turnForward("\(turn)") }
        XCTAssertTrue(back.waitForNonExistence(timeout: 10), "the pill goes once the visit is reading")
        let read = try? currentPage()
        XCTAssertEqual(read?.page, (start?.page ?? -9) + 3)
        closeBook()
        let landed = openBook().last { $0.shownPage != nil }?.shownPage
        XCTAssertEqual(landed?.href, Self.chapter)
        XCTAssertEqual(landed?.page, read?.page, "the place read to is saved, not the one saved before the visit")
    }

    func testOpenBookInUpdatesIsNotAVisit() {
        configure()
        launch(position: "appendix")
        openBook()
        XCTAssertFalse(app.buttons["readerVisitBackButton"].exists, "a normal open has no pill")
    }
}
