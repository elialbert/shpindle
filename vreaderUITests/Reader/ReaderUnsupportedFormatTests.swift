// Retired formats (task 0032): a TXT or Markdown book already in the library
// opens to the "no longer supported" message.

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

    func testTXTBookShowsUnsupportedMessage() {
        assertUnsupported(title: "Test Plain Text")
    }

    func testMarkdownBookShowsUnsupportedMessage() {
        assertUnsupported(title: "Test Markdown")
    }

    private func assertUnsupported(title: String) {
        tapBook(titled: title, in: app)
        let message = app.staticTexts["This format is no longer supported"]
        XCTAssertTrue(
            message.waitForExistence(timeout: 5),
            "'\(title)' should open to the unsupported-format message"
        )
        // Known app bug: no page to tap means no HUD, and the hidden navigation
        // bar disables the back swipe, so this screen cannot be left. The
        // expected failure turns into a real one once that is fixed.
        XCTExpectFailure("The unsupported-format screen has no way back")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.0, dy: 0.5)).press(
            forDuration: 0.05,
            thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        )
        XCTAssertTrue(message.waitForDisappearance(timeout: 5),
                      "The back swipe should close the reader")
    }
}
