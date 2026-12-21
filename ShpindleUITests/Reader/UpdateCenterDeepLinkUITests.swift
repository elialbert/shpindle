// Purpose: Task 0245. Tapping a teammate's note inside an expanded Updates row opens the real
// EPUB with that annotation's card open. Cold path: from the library through the Updates sheet.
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
        extraLaunchArguments = ["--render-book=inline", "--render-teammate-quotes",
                                "--shpindex-fixture", "--seed-update-center"] + extra
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testTappingANoteOpensTheBookWithItsCard() {
        configure()
        launch(position: "inline")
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
        let card = app.descendants(matching: .any)["annotationThread"]
        XCTAssertTrue(card.waitForExistence(timeout: 30), "the note card opens over the book")
        XCTAssertFalse(app.buttons["updatesBellButton"].isHittable, "the reader replaced the library")
        shot("2-deep-link-card")
    }

    func testALinkFiledWhileTheBookIsOpenPresentsTheCard() {
        configure(extra: ["--update-link-while-open=inline-2"])
        launch(position: "inline")
        openBook()
        let card = app.descendants(matching: .any)["annotationThread"]
        XCTAssertTrue(card.waitForExistence(timeout: 30), "the card opens for a link that arrives while the book is open")
        shot("3-already-open-card")
    }
}
