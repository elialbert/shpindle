// Purpose: Task 0205. A closed reader is freed: once the library is back, no
// EPUB coordinator, navigator, view model or publication is still alive. The
// app's memory marks carry the live counts (DEBUG weak tracking) into the
// render log. The close save (position, history, sync push) holds the view
// model and publication for a moment after the pop, so the test asks again (a
// background mark per trip to the home screen) until they are gone, bounded.
// Task 0209: the same for a PDF, which also holds one PDFView and one
// PDFDocument while open (a view-tree swap during open had built two).
// Task 0225: the PDF test waits on the app's `chrome` line for the HUD.
//
// @coordinates-with: ReaderMemoryMarks.swift, LibraryView.swift,
//   PDFReaderContainerView.swift (chrome line)

import XCTest

final class ReaderRenderMemoryTests: ReaderRenderTestCase {
    private static let readerKinds = ["epubCoordinator", "epubNavigator", "epubViewModel", "epubPublication"]
    private static let pdfKinds = ["pdfViewModel", "pdfBridgeCoordinator", "pdfView", "pdfDocument"]
    /// Trips to the home screen before a reader still alive counts as leaked.
    private static let maxChecks = 8

    func testAClosedReaderIsFreed() throws {
        launch(position: "plain")
        for round in 1...2 {
            openBook()
            turnForward("round \(round)")
            closeBook()
            var live = try mark("readerClosed", after: events().count - 1, round: round)
            var checks = 0
            while Self.readerKinds.contains(where: { live[$0] != 0 }), checks < Self.maxChecks {
                checks += 1
                let left = events().count
                XCUIDevice.shared.press(.home)
                live = try mark("background", after: left, round: round)
                app.activate()
                XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
            }
            for kind in Self.readerKinds {
                XCTAssertEqual(live[kind], 0, "\(kind) still alive after close, round \(round): \(live)")
            }
        }
    }

    func testAClosedPDFReaderIsFreedAndAnOpenOneHoldsOneView() throws {
        extraLaunchArguments = ["--perf-seed-pdf"]
        launch(position: "plain")
        let card = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'bookCard_' AND label CONTAINS %@", "Performance PDF Fixture"
        )).firstMatch
        for round in 1...2 {
            XCTAssertTrue(card.waitForHittable(timeout: 30), "PDF card, round \(round)")
            let opened = events().count
            card.tap()
            let open = try mark("readerOpen", after: opened, round: round)
            for kind in Self.pdfKinds {
                XCTAssertEqual(open[kind], 1, "one \(kind) while the PDF is open, round \(round): \(open)")
            }
            showHUD(round: round)
            let closed = events().count
            app.buttons[AccessibilityID.readerBackButton].tap()
            var live = try mark("readerClosed", after: closed, round: round)
            var checks = 0
            while Self.pdfKinds.contains(where: { live[$0] != 0 }), checks < Self.maxChecks {
                checks += 1
                let left = events().count
                XCUIDevice.shared.press(.home)
                live = try mark("background", after: left, round: round)
                app.activate()
                XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
            }
            for kind in Self.pdfKinds {
                XCTAssertEqual(live[kind], 0, "\(kind) still alive after close, round \(round): \(live)")
            }
        }
    }

    /// Task 0225: one tap on the page, then the app's own `chrome` line. Not
    /// `showReaderHUD`: on a loaded host a snapshot of the open PDF took 2-6 s,
    /// so its 3 s hittability wait ran out with the HUD already up and its next
    /// tap hid it again (tap, hide, show... until the 20 s ran out).
    private func showHUD(round: Int) {
        let tapped = events().count
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.78)).tap()
        waitForEvents(after: tapped, "the HUD shown by a tap on the page, round \(round)") { all in
            all.last { $0.event == "chrome" }?.name == "shown"
        }
    }

    private func mark(_ name: String, after count: Int, round: Int) throws -> [String: Int] {
        var found: RenderEvent?
        waitForEvents(after: count, "the \(name) memory mark, round \(round)") { all in
            found = all.last { $0.event == "memory" && $0.name == name }
            return found != nil
        }
        XCTAssertGreaterThan(found?.megabytes ?? 0, 0)
        return try XCTUnwrap(found?.live, "live counts")
    }
}
