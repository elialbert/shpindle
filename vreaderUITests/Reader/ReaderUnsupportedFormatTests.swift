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
        let message = openUnsupported(title: "Test Plain Text")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.0, dy: 0.5)).press(
            forDuration: 0.05,
            thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        )
        XCTAssertTrue(message.waitForDisappearance(timeout: 5),
                      "The back swipe should close the reader")
    }

    func testMarkdownBookShowsUnsupportedMessage() {
        let message = openUnsupported(title: "Test Markdown")
        let back = app.navigationBars.buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5) && back.isHittable,
                      "The screen should show a Back button")
        back.tap()
        XCTAssertTrue(message.waitForDisappearance(timeout: 5),
                      "Back should return to the library")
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
