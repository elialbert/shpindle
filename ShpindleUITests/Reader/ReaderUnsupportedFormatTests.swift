// A retired-format book opens to an error that can be exited in either way.

import XCTest

@MainActor
final class ReaderUnsupportedFormatTests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = launchApp(seed: .books)
    }

    override func tearDownWithError() throws {
        app = nil
    }

    func testBackSwipeReturnsFromUnsupportedTXTToLibrary() {
        let message = openUnsupported(title: "Test Plain Text")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.0, dy: 0.5)).press(
            forDuration: 0.05,
            thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        )
        assertReturnedToLibrary(from: message)
    }

    func testCloseReturnsFromUnsupportedMarkdownToLibrary() {
        let message = openUnsupported(title: "Test Markdown")
        let close = app.buttons["Close"]
        XCTAssertTrue(close.waitForHittable(timeout: 5),
                      "The unsupported-format screen should show a Close button")
        close.tap()
        assertReturnedToLibrary(from: message)
    }

    private func assertReturnedToLibrary(
        from message: XCUIElement,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertTrue(message.waitForDisappearance(timeout: 5), file: file, line: line)
        XCTAssertTrue(app.otherElements[AccessibilityID.libraryView].waitForExistence(timeout: 5),
                      "The library should be visible after exiting the reader", file: file, line: line)
    }

    private func openUnsupported(title: String) -> XCUIElement {
        tapBook(titled: title, in: app)
        let message = app.staticTexts["This format is no longer supported"]
        XCTAssertTrue(
            message.waitForExistence(timeout: 5),
            "'\(title)' should open to the unsupported-format message"
        )
        return message
    }
}
