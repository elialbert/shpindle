// Purpose: Task 0165 — PDF tap-zone page turns in the paged layout. A turn at
// the first page does not move and is not navigation: it neither overwrites
// the saved page nor stops the open restoring it. Real turns still move and
// are saved across close and reopen.
//
// @coordinates-with: PDFReaderContainerView+JumpHistory.swift (turnPage),
//   Task0160PDFLinkDragTests.swift

import XCTest

@MainActor
final class Task0165PDFBoundaryTurnTests: XCTestCase {
    func testBoundaryTurnKeepsTheSavedPage() throws {
        continueAfterFailure = false
        let app = launchApp(
            seed: .empty, resetPreferences: true, extraLaunchArguments: ["--reader-default-layout=paged"])
        app.open(try XCTUnwrap(URL(string: "shpindle-debug://seed?fixture=pdf-links")))
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")).firstMatch
        let content = app.descendants(matching: .any)["pdfReaderContainer"].firstMatch
        let label = app.buttons["readerProgressLabel"]
        let readerBack = app.buttons[AccessibilityID.readerBackButton]
        let blank = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22))
        let previous = app.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.5))
        let next = app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5))

        func open() {
            XCTAssertTrue(card.waitForHittable(timeout: 20), "book card")
            card.tap()
            XCTAssertTrue(content.waitForExistence(timeout: 30), "PDF reader")
        }
        func showHUD() {
            if !readerBack.waitForHittable(timeout: 1) { blank.tap() }
            XCTAssertTrue(readerBack.waitForHittable(timeout: 5), "HUD")
        }
        func hideHUD() {
            if readerBack.isHittable { blank.tap() }
            XCTAssertTrue(readerBack.waitForDisappearance(timeout: 5), "HUD hidden")
        }
        func assertPage(_ number: Int, _ context: String, line: UInt = #line) {
            showHUD()
            XCTAssertTrue(label.label.hasPrefix("Page \(number) "), "\(context): \(label.label)", line: line)
            hideHUD()
        }
        func close() {
            showHUD()
            readerBack.tap()
            XCTAssertTrue(card.waitForHittable(timeout: 20), "back in the library")
        }
        func shot(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = "task0165-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        open()
        assertPage(1, "opens on the first page")
        // Previous on the first page: no move.
        previous.tap()
        assertPage(1, "Previous on the first page")
        // One tap at a time: two quick taps are a double tap.
        next.tap()
        assertPage(2, "Next")
        next.tap()
        assertPage(3, "Next again")
        shot("page3")
        close()

        // Reopened: the saved page. A Previous tap at once (the open may still
        // be placing it) never leaves the reader on the placeholder first page.
        open()
        previous.tap()
        // Page 3, or page 2 if the tap came after the open placed it; never
        // the placeholder first page once the open settles.
        showHUD()
        let settled = NSPredicate { _, _ in
            label.label.hasPrefix("Page 3 ") || label.label.hasPrefix("Page 2 ")
        }
        let placed = expectation(for: settled, evaluatedWith: label)
        wait(for: [placed], timeout: 10)
        shot("reopen")
        let onPage3 = label.label.hasPrefix("Page 3 ")
        hideHUD()
        if onPage3 {
            previous.tap()
            assertPage(2, "Previous from the saved page")
        }
        previous.tap()
        assertPage(1, "Previous to the first page")
        previous.tap()  // the first page: no move
        assertPage(1, "Previous on the first page again")
        close()
        open()
        assertPage(1, "first page saved")
    }
}
