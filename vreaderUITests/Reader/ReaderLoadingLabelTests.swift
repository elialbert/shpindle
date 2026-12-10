// Purpose: Task 0080 — the bottom reader label never reads "0%" before the
// first location; once the page is up it shows a real percent.
//
// @coordinates-with: ReadiumEPUBHost+BottomChrome.swift, ReaderMarginInfo.swift

import XCTest

final class ReaderLoadingLabelTests: ReaderRenderTestCase {
    func testLabelShowsPercentOnceLocationKnown() throws {
        launch(position: "plain")
        let card = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")
        ).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 30), "book card")
        card.tap()
        let label = app.descendants(matching: .any)["readerProgressLabel"].firstMatch
        // Once a page map exists the label reads "Page N of M" instead of
        // "N percent read" (Go to page, task 0087); either means "located".
        let percent = NSPredicate(
            format: "label MATCHES %@", "^([0-9]+ percent read|Page [0-9A-Za-z]+ of [0-9]+).*")
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if !label.exists { _ = showReaderHUD(in: app, at: CGVector(dx: 0.5, dy: 0.5), timeout: 2) }
            if label.exists {
                if percent.evaluate(with: label) { return }
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTFail("label never showed a percent")
    }
}
