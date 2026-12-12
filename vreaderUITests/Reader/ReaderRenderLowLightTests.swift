// Task 0152: in the Dark theme, a screen-brightness change restyles links and
// images on the open EPUB page live — without reloading the document or moving
// the page. Brightness comes from the DEBUG fake (the simulator ignores real
// writes) and is changed with the edge gesture, as on a phone.

import XCTest

@MainActor
final class ReaderRenderLowLightTests: ReaderRenderTestCase {
    override func setUp() async throws {
        try await super.setUp()
        launchEnvironment["EDGE_BRIGHTNESS_FAKE"] = "1.0"
        launch(position: "link")
        openBook()
    }

    private func edge(_ dy: Double) -> XCUICoordinate { point(screen.width * 0.97, screen.height * dy) }

    /// Sum of the channels of a computed `rgb(r, g, b)` colour.
    private func channelSum(_ css: String?) -> Int? {
        guard let css, let open = css.firstIndex(of: "("), let close = css.firstIndex(of: ")") else { return nil }
        let parts = css[css.index(after: open)..<close].split(separator: ",")
            .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        return parts.count >= 3 ? parts.prefix(3).reduce(0, +) : nil
    }

    func testBrightnessChangeRestylesLinksAndImagesWithoutReloadOrMove() throws {
        let bright = waitForEvents(after: 0, "the page's low-light values at full brightness") {
            $0.contains { $0.event == "lowLight" && ($0.imageBrightness ?? 0) > 0.99 }
        }.last { $0.event == "lowLight" }
        let before = try currentPage()
        let mark = events().count

        // Hold on the right edge, slide down: brightness to the bottom.
        edge(0.3).press(forDuration: 1.0, thenDragTo: edge(0.9))

        let dim = waitForEvents(after: mark, "links and images to dim") {
            $0.contains { $0.event == "lowLight" && ($0.imageBrightness ?? 1) < 0.6 }
        }
        let after = try XCTUnwrap(dim.last { $0.event == "lowLight" })
        XCTAssertEqual(after.doc, bright?.doc, "the document was not reloaded")
        XCTAssertFalse(dim.contains { $0.event == "open" }, "the reader did not reopen")
        let brightSum = try XCTUnwrap(channelSum(bright?.linkColor), "link colour at full brightness")
        let dimSum = try XCTUnwrap(channelSum(after.linkColor), "link colour when dim")
        XCTAssertLessThan(dimSum, brightSum, "the link dims with the screen")
        XCTAssertEqual(try currentPage(), before, "the page did not move")
    }
}

/// Task 0157: the same live restyle reaches the highlight washes on the page.
@MainActor
final class ReaderRenderLowLightHighlightTests: ReaderRenderTestCase {
    override func setUp() async throws {
        try await super.setUp()
        launchEnvironment["EDGE_BRIGHTNESS_FAKE"] = "1.0"
        launch(position: "highlight")
        openBook()
    }

    private func edge(_ dy: Double) -> XCUICoordinate { point(screen.width * 0.97, screen.height * dy) }

    func testBrightnessChangeDimsHighlightWithoutReloadOrMove() throws {
        // The first probe may land before the washes are drawn; it fixes the document id.
        let bright = waitForEvents(after: 0, "the page's first low-light probe") {
            $0.contains { $0.event == "lowLight" }
        }.first { $0.event == "lowLight" }
        let before = try currentPage()
        let mark = events().count

        edge(0.3).press(forDuration: 1.0, thenDragTo: edge(0.9))

        let dim = waitForEvents(after: mark, "the highlight wash to dim") {
            $0.contains { $0.event == "lowLight" && ($0.highlightBrightness ?? 1) >= 0 && ($0.highlightBrightness ?? 1) < 0.6 }
        }
        let after = try XCTUnwrap(dim.last { $0.event == "lowLight" })
        XCTAssertEqual(after.doc, bright?.doc, "the document was not reloaded")
        XCTAssertFalse(dim.contains { $0.event == "open" }, "the reader did not reopen")
        XCTAssertEqual(try currentPage(), before, "the page did not move")
    }
}
