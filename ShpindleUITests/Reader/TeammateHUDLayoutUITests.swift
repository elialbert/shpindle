// Purpose: Task 0131 simulator check. With a teammate marker on the progress bar,
// the bottom HUD rows (scrubber, status labels, toolbar) must not overlap and the
// marker must not reach the book text. Screenshots go to $HUD_SHOTS_DIR (outside
// the repo) when set; $HUD_SHOT_NAME names them. $READER_THEME / $HUD_DYNAMIC_TYPE
// (xxxLarge | ax5) pick the variant; $HUD_LONG_LABEL=1 uses a very long chapter label.
//
// @coordinates-with: ReaderBottomChrome.swift, TeammateMarkersView.swift, ShpindexFixtureServer.swift

import XCTest

@MainActor
final class TeammateHUDLayoutUITests: XCTestCase {
    func testHUDRowsDoNotOverlapWithTeammateMarker() {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        let theme = env["READER_THEME"].map { ["-readerTheme", $0] } ?? []
        let type: TestDynamicType = env["HUD_DYNAMIC_TYPE"] == "ax5" ? .ax5
            : env["HUD_DYNAMIC_TYPE"] == "xxxLarge" ? .xxxLarge : .default
        let app = launchApp(
            seed: .empty, dynamicType: type,
            extraLaunchArguments: ["--shpindex-fixture", "-readerShowTimeLeft", "YES"] + theme
                + (env["HUD_LONG_LABEL"] == "1" ? ["-hudLongLeadingLabel"] : []))
        let library = app.buttons[AccessibilityID.shpindexLibraryButton]
        XCTAssertTrue(library.waitForHittable(timeout: 10))
        library.tap()
        let first = app.buttons["shpindexBookRow-00000000-0000-4000-8000-000000000001"]
        if !first.waitForExistence(timeout: 10) {
            app.buttons["Done"].firstMatch.tap()
            library.tap()
        }
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        app.buttons["shpindexSelectButton"].tap()
        first.tap()
        app.buttons["shpindexDownloadSelectedButton"].tap()
        let downloaded = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS 'On this phone'"), object: first)
        XCTAssertEqual(XCTWaiter().wait(for: [downloaded], timeout: 30), .completed)
        app.buttons["Done"].firstMatch.tap()
        tapBook(titled: "A Study in Scarlet", in: app)

        let markers = app.descendants(matching: .any).matching(
            NSPredicate(format: "label BEGINSWITH 'Teammate' AND label CONTAINS 'percent'")).firstMatch
        // The HUD starts hidden: wait for the page to be readable, tap once, wait for the HUD.
        let back = app.buttons[AccessibilityID.readerBackButton]
        XCTAssertTrue(app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 30), "page never rendered")
        if !back.isHittable {
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).tap()
        }
        XCTAssertTrue(back.waitForHittable(timeout: 30), "HUD never appeared")
        let found = markers.waitForExistence(timeout: 30)
        if !found {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "debug-no-marker"
            shot.lifetime = .keepAlways
            add(shot)
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "debug-tree"
            tree.lifetime = .keepAlways
            add(tree)
        }
        XCTAssertTrue(found)
        let label = app.descendants(matching: .any)["readerProgressLabel"]
        let contents = app.buttons["readerContentsButton"]
        XCTAssertTrue(label.waitForExistence(timeout: 10))
        XCTAssertTrue(contents.exists)

        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = env["HUD_SHOT_NAME"] ?? "hud"
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = env["HUD_SHOTS_DIR"] {
            try? shot.pngRepresentation.write(
                to: URL(fileURLWithPath: dir).appendingPathComponent("\(env["HUD_SHOT_NAME"] ?? "hud").png"))
        }

        // Row order, top to bottom: markers + scrubber, status labels, toolbar.
        XCTAssertLessThanOrEqual(markers.frame.maxY, label.frame.minY, "markers overlap the status row")
        XCTAssertLessThanOrEqual(label.frame.maxY, contents.frame.minY, "status row overlaps the toolbar")
        // The readouts must exist (not silently skipped) before their frames are checked.
        let timeLeft = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier IN {'readerTimeLeft', 'readerTimeLeftEstimating'}")).firstMatch
        let readout = app.descendants(matching: .any)["readerMetricsReadout"]
        XCTAssertTrue(readout.waitForExistence(timeout: 10), "metrics readout missing")
        XCTAssertTrue(timeLeft.waitForExistence(timeout: 10), "time-left readout missing")
        let screen = app.windows.firstMatch.frame
        for (id, right) in [("readerTimeLeft*", timeLeft), ("readerMetricsReadout", readout)] {
            XCTAssertTrue(screen.contains(right.frame), "\(id) is outside the screen: \(right.frame)")
            XCTAssertLessThanOrEqual(right.frame.maxY, contents.frame.minY, "\(id) overlaps the toolbar")
            XCTAssertGreaterThanOrEqual(right.frame.minX, label.frame.maxX, "\(id) collides with the leading label")
        }
    }
}
