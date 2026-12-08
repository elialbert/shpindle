// Purpose: Task 0053 — turning onto and past a highlighted page must not remove
// and re-add the highlight (Eli saw it flash). A DEBUG probe in the app counts
// removed decoration elements and reports them in an accessibility label.
//
// @coordinates-with: ReadiumReaderCoordinator+LineFit.swift,
//   ReadiumReaderCoordinator+DecorationProbe.swift

import XCTest

@MainActor
final class Task0053HighlightPageTurnTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testPagingOntoAndPastAHighlightNeverRebuildsIt() throws {
        // Whether the line fit drifted depended on type size against screen
        // height, so go through several sizes.
        for fontSize in [17, 18, 20, 22] {
            app = launchApp(
                seed: .multiChapterEPUB, resetPreferences: true,
                extraLaunchArguments: [
                    readerHUDAsShippedArgument, "--decoration-removal-probe",
                    // A property-list data literal for the stored typography.
                    "-readerTypography",
                    "<" + Data("{\"fontSize\":\(fontSize)}".utf8)
                        .map { String(format: "%02x", $0) }.joined() + ">",
                ]
            )
            openBookAndHighlightWord()
            try checkPaging("font size \(fontSize)")
            app.terminate()
        }
    }

    // MARK: - Helpers

    private func checkPaging(_ context: String) throws {
        let start = try report()
        XCTAssertEqual(start["highlights"], "1", context)
        print("TASK0053 \(context): \(start)")

        var page = try XCTUnwrap(start["page"])
        for round in 1...3 {
            // Past the highlighted page, then back onto it.
            for x in [0.9, 0.1] {
                let now = try turn(toX: x, from: page)
                page = try XCTUnwrap(now["page"])
                if x == 0.1 {
                    XCTAssertEqual(page, start["page"], "\(context): back on the highlighted page")
                    XCTAssertEqual(now["height"], start["height"], "\(context) round \(round): resized")
                    XCTAssertEqual(
                        now["removals"], start["removals"],
                        "\(context) round \(round): the highlight was removed and re-added")
                    XCTAssertEqual(now["highlights"], "1", context)
                }
            }
        }
    }

    private func openBookAndHighlightWord() {
        let card = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'bookCard_'")
        ).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 20))
        card.tap()

        let webView = app.webViews.firstMatch
        XCTAssertTrue(webView.waitForExistence(timeout: 45))
        XCTAssertTrue(webView.waitForSettledReaderFrame())
        let paragraph = webView.staticTexts.element(boundBy: 1)
        XCTAssertTrue(paragraph.waitForHittable(timeout: 45))
        pause(2)

        let yellow = app.buttons["Yellow highlight"]
        for dx in [0.3, 0.5, 0.2] {
            paragraph.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: 0.4))
                .press(forDuration: 1.3)
            if yellow.waitForExistence(timeout: 6) { break }
        }
        XCTAssertTrue(yellow.waitForHittable(timeout: 10), "selection card should offer a highlight")
        yellow.tap()
        XCTAssertTrue(yellow.waitForDisappearance(timeout: 5))
        pause(2)
    }

    /// The probe's "key=value" pairs for the page on screen.
    private func report() throws -> [String: String] {
        let probe = app.staticTexts["decorationRemovalProbe"]
        XCTAssertTrue(probe.waitForExistence(timeout: 10), "probe should be installed")
        return Dictionary(uniqueKeysWithValues: probe.label.split(separator: " ").compactMap {
            let pair = $0.split(separator: "=", maxSplits: 1).map(String.init)
            return pair.count == 2 ? (pair[0], pair[1]) : nil
        })
    }

    /// Taps a screen edge, waits for the other page, then for its line fit.
    private func turn(toX x: CGFloat, from old: String) throws -> [String: String] {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)).tap()
        let deadline = Date().addingTimeInterval(15)
        while try report()["page"] == old, Date() < deadline { pause(0.1) }
        XCTAssertNotEqual(try report()["page"], old, "tap should turn the page")
        // Nothing announces "the page will not resize"; give a resize time to land.
        pause(1)
        return try report()
    }

    private func pause(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }
}
