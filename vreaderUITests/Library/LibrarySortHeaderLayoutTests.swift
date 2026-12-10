// Purpose: The library sort control (44x44 hit area) must not reach into the
// Continue Reading rail above it, in grid and list mode (task 0104).
//
// @coordinates-with: LibrarySectionHeader.swift, ContinueReadingRail.swift,
//   TestSeeder+InProgress.swift, LaunchHelper.swift

import XCTest

@MainActor
final class LibrarySortHeaderLayoutTests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = launchApp(seed: .books, extraLaunchArguments: ["--seed-in-progress"])
    }

    override func tearDownWithError() throws {
        app = nil
    }

    func testSortControlDoesNotOverlapRailInGridMode() {
        ensureLibraryGridMode(in: app)
        assertSortControlClearOfRail()
    }

    func testSortControlDoesNotOverlapRailInListMode() {
        ensureLibraryListMode(in: app)
        assertSortControlClearOfRail()
    }

    private func assertSortControlClearOfRail(
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let rail = app.otherElements["continueReadingRail"]
        let sort = app.buttons[AccessibilityID.sortPicker]
        XCTAssertTrue(rail.waitForExistence(timeout: 5), "Rail should show", file: file, line: line)
        XCTAssertTrue(sort.waitForExistence(timeout: 5), file: file, line: line)

        XCTAssertGreaterThanOrEqual(sort.frame.width, 43.5, file: file, line: line)
        XCTAssertGreaterThanOrEqual(sort.frame.height, 43.5, file: file, line: line)
        XCTAssertGreaterThanOrEqual(
            sort.frame.minY + 0.5, rail.frame.maxY,
            "Sort frame \(sort.frame) must start below the rail \(rail.frame)",
            file: file, line: line
        )

        // Task 0106: the title sits near the top of the header (not ~10pt low)
        // and shares a baseline with the sort label (bottoms line up).
        let title = app.staticTexts["All books"]
        XCTAssertTrue(title.waitForExistence(timeout: 5), file: file, line: line)
        XCTAssertLessThanOrEqual(
            title.frame.minY - sort.frame.minY, 8,
            "Title \(title.frame) sits too low in the header (sort frame \(sort.frame))",
            file: file, line: line
        )
        let label = sort.staticTexts.firstMatch
        XCTAssertTrue(label.exists, file: file, line: line)
        XCTAssertLessThanOrEqual(
            abs(title.frame.maxY - label.frame.maxY), 5,
            "Title \(title.frame) and sort label \(label.frame) should share a baseline",
            file: file, line: line
        )
    }
}
