import XCTest

/// Task 0160: a touch that starts on a PDF link and drags is scrolling, not
/// following the link: it leaves no Back (a tap: Task0159PDFLinkHistoryTests).
@MainActor
final class Task0160PDFLinkDragTests: XCTestCase {
    func testDragFromLinkRecordsNoBack() throws {
        continueAfterFailure = false
        let app = launchApp(seed: .empty, resetPreferences: true)
        app.open(try XCTUnwrap(URL(string: "shpindle-debug://seed?fixture=pdf-links")))
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 20))
        card.tap()
        let content = app.descendants(matching: .any)["pdfReaderContainer"].firstMatch
        XCTAssertTrue(content.waitForExistence(timeout: 30))
        let label = app.buttons["readerProgressLabel"]
        let back = app.buttons["readerLinkHistoryBack"]
        let readerBack = app.buttons[AccessibilityID.readerBackButton]
        let blank = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22))
        func showHUD() {
            if !readerBack.waitForHittable(timeout: 1) { blank.tap() }
            XCTAssertTrue(readerBack.waitForHittable(timeout: 5), "HUD")
        }
        showHUD()
        XCTAssertTrue(label.label.hasPrefix("Page 1"), label.label)
        blank.tap()  // hide the HUD
        XCTAssertTrue(readerBack.waitForDisappearance(timeout: 5))

        // Press on the link box (middle of page 1) and drag the page up.
        let link = content.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        // Fast, so the page changes within PDFLinkTracker's one-second window.
        link.press(
            forDuration: 0.05,
            thenDragTo: content.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)),
            withVelocity: 1500, thenHoldForDuration: 0.3)
        showHUD()
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "task0160-link-drag"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertFalse(label.label.hasPrefix("Page 4"), "the drag followed the link: \(label.label)")
        XCTAssertFalse(label.label.hasPrefix("Page 1"), "the drag did not scroll: \(label.label)")
        XCTAssertFalse(back.waitForExistence(timeout: 2), "scrolling from a link left a Back")
    }
}
