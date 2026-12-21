// Purpose: Task 0245. Tapping a teammate's note inside an expanded Updates row, then "Show in
// Book" in its conversation (task 0248), opens the real EPUB with that annotation's card open. Cold path: from the library through the Updates sheet.
// Already-open path: a link filed while the book is on screen (DEBUG `--update-link-while-open`).
//
// Key decisions:
// - Runs on the render harness's `inline` book; `--render-teammate-quotes` makes the reader paint
//   the same notes the Updates row lists, and the seeder files them for that row.
//
// @coordinates-with: TeammateAnnotationLinkOpener.swift, UpdateCenterTeamNotes.swift, TestSeeder+UpdateCenter.swift

import XCTest

final class UpdateCenterDeepLinkUITests: ReaderRenderTestCase {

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

    /// PR 253 review: the card alone does not prove the jump. The default fixture book is saved in
    /// its appendix while the teammate's notes are in chapter 1, so a card over the saved page
    /// leaves the reader on `appendix.xhtml`; after a real jump the page on screen is chapter 1.
    private func assertLandedOnChapterOne(_ message: String) {
        waitForEvents(after: 0, message, timeout: 30) { lines in
            lines.last { $0.shownPage != nil }?.shownPage?.href == "chapter1.xhtml"
        }
    }

    /// Task 0248: a note opens its conversation inside Updates; "Show in Book" takes the deep link.
    private func showInBook() {
        let show = app.buttons["updatesConversationShowInBook"]
        XCTAssertTrue(show.waitForHittable(timeout: 10), "the conversation offers the book")
        show.tap()
    }

    func testTappingANoteOpensTheBookWithItsCard() {
        configure()
        launch(position: "appendix")
        let bell = app.buttons["updatesBellButton"]
        XCTAssertTrue(bell.waitForHittable(timeout: 30))
        bell.tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Sara ·'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the teammate row")
        row.tap()
        let note = app.buttons.matching(identifier: "updatesTeamNote").firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 10), "a tappable note")
        shot("1-update-center-expanded")
        note.tap()
        showInBook()
        let card = app.descendants(matching: .any)["annotationThread"]
        XCTAssertTrue(card.waitForExistence(timeout: 30), "the note card opens over the book")
        XCTAssertFalse(app.buttons["updatesBellButton"].isHittable, "the reader replaced the library")
        assertLandedOnChapterOne("the book is on the page holding the tapped note, not its saved page")
        shot("2-deep-link-card")
    }

    /// Round 2 review: saved and target places are different pages of the SAME chapter, so the
    /// saved-position broadcast (right chapter, wrong page) must not count as the landing.
    func testColdLinkWithinTheSameChapterLandsOnTheNotesPage() {
        configure(extra: ["--render-teammate-progression=0.1"])
        launch(position: "plain")
        let bell = app.buttons["updatesBellButton"]
        XCTAssertTrue(bell.waitForHittable(timeout: 30))
        bell.tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Sara ·'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the teammate row")
        row.tap()
        let note = app.buttons.matching(identifier: "updatesTeamNote").firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 10), "a tappable note")
        note.tap()
        showInBook()
        let card = app.descendants(matching: .any)["annotationThread"]
        XCTAssertTrue(card.waitForExistence(timeout: 45), "the note card opens")
        let shown = events().compactMap(\.shownPage)
        let landed = shown.last
        XCTAssertEqual(landed?.href, "chapter1.xhtml")
        XCTAssertTrue((landed?.pages ?? 0) > 3, "the chapter has several pages")
        // The book is saved at 0.85 of this chapter and the note is at 0.1 (its second page): the
        // card must be up over that page, not over the chapter's first page or the saved one.
        let ratio = Double(landed?.page ?? 99) / Double(max(landed?.pages ?? 1, 1))
        XCTAssertGreaterThanOrEqual(landed?.page ?? 0, 1, "the reader moved off the chapter's first page to the note")
        XCTAssertLessThan(ratio, 0.3, "the reader is on the note's page, not the saved one, when the card is up")
        shot("4-same-chapter-card")
    }

    func testALinkFiledWhileTheBookIsOpenPresentsTheCard() {
        configure(extra: ["--update-link-while-open=inline-2"])
        launch(position: "appendix")
        openBook()
        let card = app.descendants(matching: .any)["annotationThread"]
        XCTAssertTrue(card.waitForExistence(timeout: 30), "the card opens for a link that arrives while the book is open")
        assertLandedOnChapterOne("the open book moved to the page holding the linked note")
        shot("3-already-open-card")
    }
}
