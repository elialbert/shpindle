// Purpose: Task 0077 — reopening a book shows the picture of the page that was
// left, then the live page at the same position.
//
// Key decisions:
// - The app records `snapshotShown` and `snapshotCleared` marks (DEBUG), so the
//   test reads order from the app's own log, never from sleeps.
//
// @coordinates-with: OpenSnapshotModel.swift, ReaderRenderRecorder.swift

import XCTest

final class ReaderRenderSnapshotTests: ReaderRenderTestCase {
    private func steps(_ events: [RenderEvent]) -> [String: Double] {
        var result: [String: Double] = [:]
        for event in events where event.event == "mark" {
            if let name = event.name, let time = event.sinceTap, result[name] == nil { result[name] = time }
        }
        return result
    }

    func testReopenShowsSnapshotThenTheLivePageAtTheSamePosition() throws {
        launch(position: "ink")
        let first = steps(openBook())
        XCTAssertNil(first["snapshotShown"], "nothing was left yet: \(first)")
        let firstPage = try currentPage()
        closeBook()

        let reopened = openBook()
        let marks = steps(reopened)
        let shown = try XCTUnwrap(marks["snapshotShown"], "no snapshot on reopen; marks \(marks)")
        let cleared = try XCTUnwrap(marks["snapshotCleared"], "snapshot never removed; marks \(marks)")
        let reveal = try XCTUnwrap(marks["reveal"], "no reveal; marks \(marks)")
        XCTAssertLessThan(shown, reveal, "snapshot must come before the live page")
        XCTAssertLessThanOrEqual(reveal, cleared + 1)
        XCTAssertEqual(try currentPage(), firstPage, "live page differs from the one left")
        print(String(format: "SNAPSHOT-TIMING tap→snapshot=%.0f tap→live=%.0f", shown, reveal))
    }
}
