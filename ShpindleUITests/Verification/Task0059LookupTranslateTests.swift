// Purpose: Task 0059 — a text selection offers Look Up and Translate, each
// presents the system UI, and the reader keeps working afterwards.
// EPUB (Readium) and PDF.
//
// @coordinates-with: SelectionPopoverPresenter.swift, DictionarySheet.swift

import XCTest

@MainActor
final class Task0059LookupTranslateTests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    override func tearDownWithError() throws {
        app = nil
    }

    private func openFirstBook() {
        let card = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")
        ).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20), "seeded book card should exist")
        for _ in 0..<3 {
            if card.exists { card.tap() }
            if showReaderHUD(in: app, timeout: 15) { break }
        }
        XCTAssertTrue(showReaderHUD(in: app, timeout: 5), "reader should open")
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "task0059-\(name)"; shot.lifetime = .keepAlways; add(shot)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "task0059-\(name)-tree"; tree.lifetime = .keepAlways; add(tree)
    }

    /// Selects at `point`, taps `action`, and checks the menu gave way.
    private func choose(_ action: String, selectingAt point: XCUICoordinate) {
        point.press(forDuration: 1.2)
        let button = app.buttons[action]
        XCTAssertTrue(button.waitForHittable(timeout: 8), "menu should offer \(action)")
        XCTAssertTrue(app.buttons["selectionPopoverLookUp"].isHittable)
        XCTAssertTrue(app.buttons["selectionPopoverTranslate"].isHittable)
        XCTAssertTrue(app.buttons["selectionPopoverNote"].isHittable)
        XCTAssertTrue(app.buttons["Yellow highlight"].isHittable)
        attach("menu-before-\(action)")
        button.tap()
        XCTAssertTrue(button.waitForDisappearance(timeout: 5), "the menu should close")
    }

    /// The dictionary is system UI: its close button is `DDUIDone` on current
    /// iOS ("Done" before that), and its title is the term looked up.
    private func assertDictionaryAndClose(term: String? = nil) {
        let done = app.buttons.matching(
            NSPredicate(format: "identifier == 'DDUIDone' OR label == 'Done'")
        ).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 20), "system dictionary should appear")
        if let term {
            XCTAssertTrue(app.navigationBars[term].waitForExistence(timeout: 5),
                          "the dictionary should show the selected word")
        }
        attach("lookup")
        done.tap()
        XCTAssertTrue(done.waitForDisappearance(timeout: 10), "dictionary should close")
    }

    /// The translation sheet is system UI, half height, and its content is out of
    /// reach (blank on the simulator), so check the sheet itself and drag it away.
    private func assertTranslationAndClose() {
        let grabber = app.buttons["Sheet Grabber"]
        XCTAssertTrue(grabber.waitForExistence(timeout: 20), "translation sheet should appear")
        XCTAssertFalse(app.buttons["DDUIDone"].exists, "Translate opened the dictionary")
        attach("translate")
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99))
        grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: bottom)
        XCTAssertTrue(grabber.waitForDisappearance(timeout: 10), "translation sheet should close")
    }

    func test_epub_lookUpAndTranslate_presentSystemUI_readerStillWorks() {
        app = launchApp(seed: .epubFixture, resetPreferences: true)
        openFirstBook()
        XCTAssertTrue(
            app.buttons[AccessibilityID.readerSettingsButton].waitForExistence(timeout: 20))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons[AccessibilityID.readerBackButton].waitForDisappearance(timeout: 5))
        let paragraph = app.webViews.staticTexts.element(boundBy: 1)
        XCTAssertTrue(paragraph.waitForHittable(timeout: 45))
        let word = paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.12))
        let frameBefore = paragraph.frame

        choose("selectionPopoverLookUp", selectingAt: word)
        assertDictionaryAndClose(term: "first")
        XCTAssertEqual(paragraph.frame, frameBefore, "Look Up moved the page")

        choose("selectionPopoverTranslate", selectingAt: word)
        assertTranslationAndClose()
        XCTAssertEqual(paragraph.frame, frameBefore, "Translate moved the page")

        // A plain tap still toggles the HUD.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons[AccessibilityID.readerBackButton].waitForExistence(timeout: 8),
                      "a tap should show the HUD again")
    }

    /// Task 0088: the first Look Up after opening a book showed the dictionary
    /// for about a second, then something closed it. Select right after open,
    /// with no warm-up, and check the dictionary is still up once the reader's
    /// deferred open work has had time to run.
    func test_epub_firstLookUpAfterOpen_staysPresented() {
        app = launchApp(seed: .epubFixture, resetPreferences: true)
        openFirstBook()
        let paragraph = app.webViews.staticTexts.element(boundBy: 1)
        XCTAssertTrue(paragraph.waitForHittable(timeout: 45))
        let word = paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.12))

        choose("selectionPopoverLookUp", selectingAt: word)
        assertDictionaryStaysUp()
    }

    /// Task 0088: the dictionary must not belong to SwiftUI view state. The
    /// launch argument rebuilds the view that hosts Look Up a second after the
    /// request (the reader re-rendering around it); the dictionary stays up.
    func test_epub_lookUp_survivesHostRebuild() {
        app = launchApp(seed: .epubFixture, resetPreferences: true,
                        extraLaunchArguments: ["--uitest-rebuild-lookup-host"])
        openFirstBook()
        let paragraph = app.webViews.staticTexts.element(boundBy: 1)
        XCTAssertTrue(paragraph.waitForHittable(timeout: 45))
        let word = paragraph.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.12))

        choose("selectionPopoverLookUp", selectingAt: word)
        assertDictionaryStaysUp()
        // The rebuild (one second after the request) must really have
        // happened while the dictionary was up, or this test proves nothing.
        let rebuilds = app.descendants(matching: .any)["lookupObserverRebuilds"]
        let rebuilt = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == '1'"), object: rebuilds)
        XCTAssertEqual(XCTWaiter().wait(for: [rebuilt], timeout: 10), .completed,
                       "the Look Up observer should have been rebuilt once")
    }

    /// Waits for the dictionary, checks nothing closes it, then closes it.
    private func assertDictionaryStaysUp() {
        let done = app.buttons.matching(
            NSPredicate(format: "identifier == 'DDUIDone' OR label == 'Done'")
        ).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 20), "system dictionary should appear")
        // Bounded wait for the failure: the sheet closing on its own.
        let closed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"), object: done)
        let result = XCTWaiter().wait(for: [closed], timeout: 6)
        attach("lookup-after-wait")
        XCTAssertEqual(result, .timedOut, "the dictionary closed without the user")
        done.tap()
        XCTAssertTrue(done.waitForDisappearance(timeout: 10), "dictionary should close")
    }

    func test_pdf_lookUpAndTranslate_presentSystemUI() throws {
        app = launchApp(seed: .empty, resetPreferences: true)
        app.open(try XCTUnwrap(URL(string: "shpindle-debug://seed?fixture=multi-page-pdf")))
        openFirstBook()
        let page = app.descendants(matching: .any)["pdfReaderContainer"].firstMatch
        XCTAssertTrue(page.waitForHittable(timeout: 20))
        let word = app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        // Wait for the page to render before selecting.
        XCTAssertTrue(app.staticTexts.firstMatch.waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 2)

        choose("selectionPopoverLookUp", selectingAt: word)
        assertDictionaryAndClose()

        choose("selectionPopoverTranslate", selectingAt: word)
        assertTranslationAndClose()
    }
}
