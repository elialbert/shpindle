// Purpose: Task 0212 — rotation without the app's cover. Readium keeps the
// page on screen while it reloads the spread for the new width, so every
// frame shows the reader's place, however fast the device turns.
//
// @coordinates-with: ReaderRenderFrameTests.swift (the shared assertions),
//   Readium/Sources/Navigator/Toolkit/PaginationView.swift

import XCTest

@MainActor
final class ReaderRenderRotationTests: ReaderRenderTestCase {

    /// Task 0212: turning back and forth faster than Readium reloads the
    /// spread (each turn toggles two-page spreads) keeps the place in view.
    func testRapidRotationKeepsThePlaceInView() throws {
        launch(position: "ink")
        openBook()
        let before = try currentPage()

        let mark = events().count
        XCUIDevice.shared.orientation = .landscapeLeft
        XCUIDevice.shared.orientation = .portrait
        XCUIDevice.shared.orientation = .landscapeLeft
        XCUIDevice.shared.orientation = .portrait
        let session = waitForEvents(after: mark, "the reader to settle after rotating back and forth") {
            $0.last?.event == "settled" && $0.contains { $0.event == "page" }
        }

        try assertStaysAtPlace(session, progression: 0.30, "rotating back and forth")
        assertPageAlwaysInView(session, "rotating back and forth")
        assertNoInkWithoutPage(session, "rotating back and forth")
        XCTAssertEqual(try currentPage(), before, "back in portrait on the same page")
    }
}
