// Purpose: Task 0227. Tapping a teammate's highlight opens its thread; a reply typed
// there (keyboard up, field still visible) is saved as your highlight and folds into
// the teammate's: the page keeps one highlight, with your badge stacked after
// theirs. Runs on the real chapter HTML and WebKit.
//
// Key decisions:
// - `--render-teammate-thread` (DEBUG) gives the painted teammate and quote UUID ids,
//   as the server does, so a reply can name them.
// - The page is read from the recorder: `teammates` lines count the teammate
//   highlights and badges; `decorations` reports a touch point while one of your own
//   highlights is drawn.
// - `SHOTS_DIR` (TEST_RUNNER_SHOTS_DIR) saves the screenshots the task asks for.
//
// @coordinates-with: AnnotationThreadSheet.swift, AnnotationThreads.swift,
//   ReadiumDecorationHighlightAdapter+Teammates.swift, TeamPresenceController.swift

import XCTest

final class ReaderRenderReplyThreadTests: ReaderRenderTestCase {

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir + "/0227-\(name).png"))
    }

    func testReplyFromTheThreadFoldsIntoTheTeammatesHighlight() throws {
        launchEnvironment["SHPINDLE_RENDER_TEAMMATES"] = "1"
        launchEnvironment["SHPINDLE_RENDER_AIMS"] = "counts"
        extraLaunchArguments = ["--render-book=inline", "--render-teammate-quotes", "--render-teammate-thread"]
        launch(position: "inline")
        openBook()

        let before = waitForEvents(after: 0, "the teammate quotes to be drawn and the aim found") { lines in
            lines.last { $0.event == "teammates" }?.texts?.count == 2
                && lines.last { $0.aims?["counts"]?.isEmpty == false } != nil
        }
        let badgesBefore = before.last { $0.event == "teammates" }?.badges?.count ?? 0
        XCTAssertEqual(badgesBefore, 2, "one badge per teammate highlight")
        let aim = try XCTUnwrap(before.last { $0.aims?["counts"]?.isEmpty == false }?.aims?["counts"]?.first)
        point(aim[0], aim[1]).tap()

        let thread = app.descendants(matching: .any)["annotationThread"]
        XCTAssertTrue(thread.waitForExistence(timeout: 10), "the thread opens on a tap")
        XCTAssertEqual(app.staticTexts["teammateAnnotationTitle"].label, "sara's highlight")
        XCTAssertTrue(app.descendants(matching: .any)["teammateAnnotationNote"].exists, "the teammate's note shows")

        let field = app.descendants(matching: .any)["annotationThreadReplyField"]
        XCTAssertTrue(field.waitForHittable(timeout: 10), "reply field")
        XCTAssertEqual(field.label, "Reply to sara", "VoiceOver names whom the reply goes to")
        field.tap()
        field.typeText("Agreed, lovely line")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 10), "keyboard")
        XCTAssertLessThanOrEqual(field.frame.maxY, keyboard.frame.minY + 1, "the keyboard does not cover the field")
        let send = app.buttons["annotationThreadSend"]
        XCTAssertTrue(send.isHittable, "send is above the keyboard")
        XCTAssertEqual(send.label, "Send reply")
        shot("02-reply-field-keyboard")
        let sent = events().count
        send.tap()

        let reply = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'annotationThreadReply-own-'")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 10), "the reply is listed under the root")
        XCTAssertEqual(reply.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@", "Reply from You: Agreed, lovely line")).count, 1,
                       "VoiceOver reads who replied and what")
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5), "a sent reply puts the keyboard away")
        shot("01-thread-root-and-reply")

        // Close the sheet; the page keeps one highlight there, badges S then E.
        // A tap on the dimmed page above the sheet (the grabber toggles the height:
        // full height first goes back to half).
        let grabber = app.buttons["Sheet Grabber"]
        for _ in 0..<3 where thread.exists {
            if (grabber.value as? String) == "Expanded" { grabber.tap() }
            point(screen.width / 2, 120).tap()
            _ = thread.waitForNonExistence(timeout: 3)
        }
        XCTAssertFalse(thread.exists, "the sheet closes")
        let after = waitForEvents(after: sent, "the reply to fold into the teammate's highlight") { lines in
            lines.last { $0.event == "teammates" }?.badges?.count == badgesBefore + 1
        }
        XCTAssertEqual(after.last { $0.event == "teammates" }?.texts?.count, 2,
                       "the teammate highlights are still drawn once each")
        XCTAssertEqual(events().last { $0.event == "decorations" }?.drawn, 0,
                       "no highlight of yours drawn for the reply")
        shot("03-folded-highlight-stacked-badges")

        // The folded highlight still opens the same thread, with your reply in it.
        point(aim[0], aim[1]).tap()
        XCTAssertTrue(thread.waitForExistence(timeout: 10), "the folded highlight opens the thread")
        XCTAssertTrue(reply.waitForExistence(timeout: 5), "with your reply in it")
    }
}
