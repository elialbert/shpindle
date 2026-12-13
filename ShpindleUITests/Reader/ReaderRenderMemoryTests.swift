// Purpose: Task 0205. A closed reader is freed: once the library is back, no
// EPUB coordinator, navigator, view model or publication is still alive. The
// app's `readerClosed` memory mark carries the live counts (DEBUG weak
// tracking) into the render log.
//
// @coordinates-with: ReaderMemoryMarks.swift, LibraryView.swift

import XCTest

final class ReaderRenderMemoryTests: ReaderRenderTestCase {
    private static let readerKinds = ["epubCoordinator", "epubNavigator", "epubViewModel", "epubPublication"]

    func testAClosedReaderIsFreed() throws {
        launch(position: "plain")
        for round in 1...2 {
            openBook()
            turnForward("round \(round)")
            closeBook()
            let closed = events().count
            var mark: RenderEvent?
            waitForEvents(after: closed - 1, "the reader-closed memory mark, round \(round)") { all in
                mark = all.last { $0.event == "memory" && $0.name == "readerClosed" }
                return mark != nil
            }
            let live = try XCTUnwrap(mark?.live, "live counts")
            for kind in Self.readerKinds {
                XCTAssertEqual(live[kind], 0, "\(kind) still alive after close, round \(round): \(live)")
            }
            XCTAssertGreaterThan(mark?.megabytes ?? 0, 0)
        }
    }
}
