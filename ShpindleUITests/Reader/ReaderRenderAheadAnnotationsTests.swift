// Purpose: Task 0223. The Annotations sheet marks "You are here" and keeps the
// highlights ahead of the reader behind one row (spoiler-safe) until shown.
//
// Seed: the render book left at `highlight` (55% of the chapter); its highlights
// run from 52% to 59%, so some are behind the reader and some ahead.
// With `TEST_RUNNER_SHOTS_DIR` set, the tests also save screenshots there (outside the repo).
//
// @coordinates-with: HighlightsSheet+Ahead.swift, AnnotationReadingSplit.swift,
//   TestSeeder+ReaderRender.swift

import XCTest

final class ReaderRenderAheadAnnotationsTests: ReaderRenderTestCase {
    /// A highlight text that can only be ahead of the reader at 55% (tide 142 sits at 59%).
    private let aheadText = "The keeper counts tide 142"

    private func shot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir + "/0223-\(name).png"))
    }

    private func openSheet() {
        XCTAssertTrue(showReaderHUD(in: app, at: blankOffset()), "HUD")
        let button = app.buttons[AccessibilityID.readerAnnotationsButton]
        XCTAssertTrue(button.waitForHittable(timeout: 10), "Notes button")
        button.tap()
        XCTAssertTrue(app.otherElements[AccessibilityID.highlightsSheet].waitForExistence(timeout: 10), "sheet")
        XCTAssertTrue(app.buttons["annotationsAheadToggle"].waitForExistence(timeout: 10), "ahead row")
    }

    private func aheadTextCount() -> Int {
        app.otherElements[AccessibilityID.highlightsSheet].descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", aheadText, aheadText)).count
    }

    private func checkHiddenThenShown(_ tag: String) {
        openSheet()
        XCTAssertTrue(app.otherElements["annotationsYouAreHere"].exists
                      || app.staticTexts["annotationsYouAreHere"].exists, "marker")
        let toggle = app.buttons["annotationsAheadToggle"]
        XCTAssertTrue(toggle.label.contains("ahead of you"), toggle.label)
        XCTAssertEqual(aheadTextCount(), 0, "ahead text is not in the accessibility tree")
        XCTAssertFalse(app.otherElements["annotationsAheadRow"].exists)
        shot("\(tag)-collapsed")

        toggle.tap()
        XCTAssertTrue(app.otherElements["annotationsAheadRow"].firstMatch.waitForExistence(timeout: 10), "ahead rows shown")
        shot("\(tag)-shown")
    }

    func testAheadRowsAreHiddenUntilShownAndHiddenAgainOnReopen() {
        launch(position: "highlight")
        openBook()
        checkHiddenThenShown("light")

        // Close and reopen: hidden again.
        let sheet = app.otherElements[AccessibilityID.highlightsSheet]
        let top = sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.0)).withOffset(CGVector(dx: 0, dy: 6))
        top.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99)))
        XCTAssertTrue(app.otherElements[AccessibilityID.highlightsSheet].waitForNonExistence(timeout: 10))
        openSheet()
        XCTAssertEqual(aheadTextCount(), 0, "hidden again after reopening")
        XCTAssertFalse(app.otherElements["annotationsAheadRow"].exists)
    }

    func testDarkMode() {
        extraLaunchArguments = ["--force-dark"]
        launch(position: "highlight")
        openBook()
        checkHiddenThenShown("dark")
    }
}
