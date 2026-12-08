// Retired formats (task 0032): a TXT or Markdown book already in the library
// opens to the "no longer supported" message, and back navigation still works.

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
        XCTAssertTrue(
            app.staticTexts["This format is no longer supported"].waitForExistence(timeout: 5),
            "'\(title)' should open to the unsupported-format message"
        )
        // No page to tap here, so no HUD: leave with the back swipe.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.0, dy: 0.5)).press(
            forDuration: 0.05,
            thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
        )
        XCTAssertTrue(
            app.otherElements[AccessibilityID.libraryView].waitForExistence(timeout: 5),
            "Back should return to the library"
        )
    }
}
