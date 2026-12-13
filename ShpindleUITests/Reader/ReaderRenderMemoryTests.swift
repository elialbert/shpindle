// Purpose: Task 0205. A closed reader is freed: once the library is back, no
// EPUB coordinator, navigator, view model or publication is still alive. The
// app's memory marks carry the live counts (DEBUG weak tracking) into the
// render log. The close save (position, history, sync push) holds the view
// model and publication for a moment after the pop, so the test asks again (a
// background mark per trip to the home screen) until they are gone, bounded.
//
// @coordinates-with: ReaderMemoryMarks.swift, LibraryView.swift

import XCTest

final class ReaderRenderMemoryTests: ReaderRenderTestCase {
    private static let readerKinds = ["epubCoordinator", "epubNavigator", "epubViewModel", "epubPublication"]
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
