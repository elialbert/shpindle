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

    /// Task 0214: the book is left open and the app killed in the background. The
    /// launch that reopens it shows the picture of that page in its first frame
    /// (the restore cover) and in the reader until the live page is revealed, never
    /// a blank cover in between, and lands on the same page.
    func testColdRestoreShowsThePictureFromTheFirstFrameToThePage() throws {
        launch(position: "ink")
        openBook()
        let leftPage = try currentPage()
        let left = events().count
        XCUIDevice.shared.press(.home)
        // iOS kills only an app that has reached the background, and only then is
        // the open book marked to come back (`markOpenBookSurvived`): wait for that
        // too, not just the saves made on `.inactive`.
        waitForEvents(after: left, "the picture and position saved, and the app in the background") {
            $0.contains { $0.event == "snapshotSaved" }
                && $0.contains { $0.event == "mark" && $0.name == "backgroundSaved" }
                && $0.contains { $0.event == "memory" && $0.name == "background" }
        }

        let relaunched = events().count
        relaunch(restoringOpenBook: true)
        let restored = waitForEvents(after: relaunched, "the launch to reopen the book") {
            $0.contains { $0.event == "open" } && $0.last?.event == "settled"
        }
        let cover = restored.first { $0.event == "restoreCover" }
        XCTAssertEqual(cover?.name, "picture", "the first frame must show the page, not a plain cover")
        let marks = steps(restored)
        let shown = try XCTUnwrap(marks["snapshotShown"], "no picture in the reader; marks \(marks)")
        let reveal = try XCTUnwrap(marks["reveal"], "no reveal; marks \(marks)")
        XCTAssertLessThan(shown, reveal, "the picture must be up before the live page")
        XCTAssertNil(marks["snapshotDropped"], "the picture was of another page; marks \(marks)")
        XCTAssertNotNil(marks["snapshotCleared"], "the picture must fade into the live page")
        XCTAssertEqual(try currentPage(), leftPage, "live page differs from the one left")
    }
}
