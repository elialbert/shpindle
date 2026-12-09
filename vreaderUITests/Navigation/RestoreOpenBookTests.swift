import XCTest

/// Task 0076: a cold relaunch while a book is open returns to the reader.
@MainActor
final class RestoreOpenBookTests: XCTestCase {
    func testRelaunchRestoresOpenBook() throws {
        continueAfterFailure = false
        var app = launchApp(seed: .epubFixture, extraLaunchArguments: ["--restore-open-book"])
        tapFirstBook(in: app)
        XCTAssertTrue(showReaderHUD(in: app), "Reader should open")
        app.terminate()

        app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--uitesting-no-seed", "--restore-open-book"]
        app.launch()
        XCTAssertTrue(app.buttons[AccessibilityID.readerBackButton].waitForExistence(timeout: 15)
                      || showReaderHUD(in: app),
                      "Relaunch should land in the reader, not the library")
    }
}
