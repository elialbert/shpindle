// Task 0134: hold then slide on the right edge shows the brightness bar;
// a quick swipe there does not.

import XCTest

@MainActor
final class EdgeBrightnessGestureUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = launchApp(seed: .epubFixture, resetPreferences: true,
                        extraLaunchEnvironment: ["EDGE_BRIGHTNESS_FADE_SECONDS": "8"])
        tapFirstBook(in: app)
        XCTAssertTrue(showReaderHUD(in: app), "reader should open")
    }

    private func edgePoint(_ dy: CGFloat) -> XCUICoordinate {
        let w = app.windows.firstMatch
        return w.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: dy))
    }

    func testHoldThenDragShowsBrightnessBar() {
        let bar = app.descendants(matching: .any)["edgeBrightnessBar"]
        let start = edgePoint(0.6)
        start.press(forDuration: 1.0, thenDragTo: edgePoint(0.3))
        // The bar is visible during/just after the drag (fades ~1s after release).
        XCTAssertTrue(bar.waitForExistence(timeout: 3), "hold + drag on the right edge shows the bar")
    }

    func testQuickSwipeOnEdgeDoesNotShowBar() {
        let bar = app.descendants(matching: .any)["edgeBrightnessBar"]
        edgePoint(0.6).press(forDuration: 0.05, thenDragTo: edgePoint(0.4))
        XCTAssertFalse(bar.waitForExistence(timeout: 1.5), "a quick brush must not activate")
    }
}
