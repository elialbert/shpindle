// Purpose: Multi-select download in the Shpindex library sheet (task 0043),
// driven against the in-process fixture server (`--shpindex-fixture`).
//
// @coordinates-with: ShpindexFixtureServer.swift, ShpindexLibraryView.swift

import XCTest

@MainActor
final class ShpindexLibraryUITests: XCTestCase {
    func testSelectAllWithinASearchDownloadsTheBatchAndListsTheFailure() {
        continueAfterFailure = false
        let app = launchApp(seed: .empty, extraLaunchArguments: ["--shpindex-fixture"])

        let library = app.buttons[AccessibilityID.shpindexLibraryButton]
        XCTAssertTrue(library.waitForHittable(timeout: 10))
        library.tap()

        let outside = app.buttons["shpindexBookRow-00000000-0000-4000-8000-000000000005"]
        let first = app.buttons["shpindexBookRow-00000000-0000-4000-8000-000000000001"]
        let select = app.buttons["shpindexSelectButton"]
        if !first.waitForExistence(timeout: 10) {
            // The sheet opened before the fixture sign-in finished: reopen it.
            app.buttons["Done"].firstMatch.tap()
            XCTAssertTrue(library.waitForHittable(timeout: 5))
            library.tap()
        }
        XCTAssertTrue(first.waitForExistence(timeout: 10))

        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("a")
        XCTAssertTrue(outside.waitForNonExistence(timeout: 10), "search should narrow the list")

        XCTAssertTrue(select.waitForHittable(timeout: 5), "Select stays reachable while searching")
        select.tap()

        let download = app.buttons["shpindexDownloadSelectedButton"]
        XCTAssertTrue(download.waitForExistence(timeout: 5))
        XCTAssertFalse(download.isEnabled)

        let selectAll = app.buttons["shpindexSelectAllButton"]
        XCTAssertTrue(selectAll.waitForHittable(timeout: 5))
        selectAll.tap()
        expect(download, label: "Download 4")
        first.tap()
        expect(download, label: "Download 3")
        XCTAssertFalse(first.isSelected)
        first.tap()
        expect(download, label: "Download 4")

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "select-mode-search"
        shot.lifetime = .keepAlways
        add(shot)

        download.tap()
        XCTAssertTrue(select.waitForExistence(timeout: 5), "downloading leaves select mode")
        XCTAssertTrue(app.staticTexts["Failed"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["Retry"].firstMatch.exists)
        expect(first, containing: "On this phone")

        // Downloaded books cannot be selected again; the failed one can.
        select.tap()
        XCTAssertFalse(first.isEnabled)
        selectAll.tap()
        expect(download, label: "Download 1")
        app.buttons["shpindexSelectCancelButton"].tap()
        XCTAssertTrue(download.waitForNonExistence(timeout: 5))
    }

    private func expect(_ element: XCUIElement, label: String, file: StaticString = #filePath, line: UInt = #line) {
        let match = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: element)
        XCTAssertEqual(XCTWaiter().wait(for: [match], timeout: 5), .completed, element.label, file: file, line: line)
    }

    private func expect(_ element: XCUIElement, containing text: String, file: StaticString = #filePath, line: UInt = #line) {
        let match = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", text), object: element
        )
        XCTAssertEqual(XCTWaiter().wait(for: [match], timeout: 20), .completed, element.label, file: file, line: line)
    }
}
