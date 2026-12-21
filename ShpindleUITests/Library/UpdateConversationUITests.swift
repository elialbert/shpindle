// Purpose: Task 0248 simulator check. Updates → teammate row → note pushes its conversation:
// book, chapter and page label on top, the quote in context and the thread; a reply posted
// there shows at once; Back returns to the expanded list. An ahead note's conversation says so.
//
// Runs on the real `mini-epub3` fixture (`.epubFixture`), so the page label is resolved from
// the book itself (the Updates list never builds it).
//
// @coordinates-with: UpdateConversationView.swift, UpdateCenterView.swift, TestSeeder+UpdateCenter.swift

import XCTest

@MainActor
final class UpdateConversationUITests: XCTestCase {

    private func launch() -> XCUIApplication {
        launchApp(
            seed: .epubFixture, colorScheme: .light, resetPreferences: true,
            extraLaunchArguments: ["--shpindex-fixture", "--seed-update-center", "-readerTheme", "paper"])
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    private func labelled(_ app: XCUIApplication, id: String, containing part: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@", id, part)).firstMatch
    }

    private func openRow(_ app: XCUIApplication) {
        let bell = app.buttons["updatesBellButton"]
        XCTAssertTrue(bell.waitForHittable(timeout: 15))
        bell.tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Sara · 3 notes'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the teammate row")
        row.tap()
    }

    func testNoteOpensItsConversationWithPageThreadAndInlineReply() {
        let app = launch()
        openRow(app)
        let note = labelled(app, id: "updatesTeamNote", containing: "A passage you have read")
        XCTAssertTrue(note.waitForExistence(timeout: 10), "a read note in the expanded row")
        note.tap()

        let header = element(app, "updatesConversationHeader")
        XCTAssertTrue(header.waitForExistence(timeout: 10), "the conversation is pushed inside Updates")
        XCTAssertTrue(header.label.contains("Mini EPUB Fixture"), "header: \(header.label)")
        // The page label fills in once the book's page map is ready.
        let paged = NSPredicate(format: "label CONTAINS 'Page '")
        expectation(for: paged, evaluatedWith: header)
        waitForExpectations(timeout: 20)
        XCTAssertFalse(element(app, "updatesConversationAhead").exists, "a read note is not ahead")
        let quote = labelled(app, id: "teammateAnnotationQuote", containing: "A passage you have read")
        XCTAssertTrue(quote.exists, "the quote")
        XCTAssertTrue(quote.label.contains("Nobody slept"), "the sentence around it: \(quote.label)")
        XCTAssertTrue(labelled(app, id: "teammateAnnotationNote", containing: "Sara's thought on n2").exists,
                      "the note in the thread")
        XCTAssertFalse(app.buttons["updatesBellButton"].isHittable, "still inside Updates, not the reader")
        attach("1-conversation")

        let field = element(app, "annotationThreadReplyField")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(field.label.contains("Reply to Sara"), "the reply field is labelled: \(field.label)")
        field.tap()
        field.typeText("Agreed, see you tomorrow")
        app.buttons["annotationThreadSend"].tap()
        let reply = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'Reply from You: Agreed, see you tomorrow'")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 10), "the reply shows in the thread at once")
        attach("2-replied")

        app.navigationBars.buttons["Updates"].tap()
        XCTAssertTrue(note.waitForHittable(timeout: 10), "Back returns to the expanded list")
        XCTAssertTrue(app.buttons["annotationsAheadToggle"].exists, "the row is still expanded")

        // Reopening shows the saved reply (it is in the store, not only on screen).
        note.tap()
        XCTAssertTrue(reply.waitForExistence(timeout: 10), "the reply is saved")
        app.navigationBars.buttons["Updates"].tap()

        // An ahead note is still only reachable through the toggle, and says it is ahead.
        let toggle = app.buttons["annotationsAheadToggle"]
        XCTAssertTrue(toggle.waitForHittable(timeout: 10))
        toggle.tap()
        let ahead = labelled(app, id: "updatesTeamNote", containing: "The butler did it")
        XCTAssertTrue(ahead.waitForExistence(timeout: 5))
        ahead.tap()
        XCTAssertTrue(element(app, "updatesConversationAhead").waitForExistence(timeout: 10),
                      "the ahead note's conversation is tagged")
        attach("3-ahead")
    }

    private func attach(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        if let dir = ProcessInfo.processInfo.environment["UPDATES_SHOT_DIR"] {
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }
}
