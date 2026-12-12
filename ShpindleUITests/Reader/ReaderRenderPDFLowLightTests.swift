// Task 0170: in the Dark theme a PDF page dims with the screen like an EPUB page.
// Brightness starts at 1.0 (DEBUG fake; the simulator ignores real writes) and
// is slid down with the edge gesture, as on a phone. The page must get darker
// while staying where it is and without the document loading again.

import XCTest

@MainActor
final class ReaderRenderPDFLowLightTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--seed-reader-render", "--perf-seed-pdf"]
        app.launchEnvironment["EDGE_BRIGHTNESS_FAKE"] = "1.0"
        app.launch()
    }

    override func tearDown() async throws { app?.terminate() }

    private func edge(_ dy: Double) -> XCUICoordinate {
        let size = app.frame.size
        return app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: size.width * 0.97, dy: size.height * dy))
    }

    /// A coarse grid of luma values (0...255) of the screen.
    private func lumaGrid(columns: Int = 60, rows: Int = 130) throws -> [Double] {
        let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        var pixels = [UInt8](repeating: 0, count: columns * rows)
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: columns,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: columns, height: rows))
        return pixels.map(Double.init)
    }

    /// The page's brightest area (its paper), ignoring the black gutters.
    private func paper(_ grid: [Double]) -> Double { grid.sorted()[Int(Double(grid.count) * 0.9)] }

    /// Share of cells that are text (below half the paper) in both grids or neither.
    private func sameLayout(_ a: [Double], _ b: [Double]) -> Double {
        let (pa, pb) = (paper(a), paper(b))
        let same = zip(a, b).filter { ($0 < pa * 0.5) == ($1 < pb * 0.5) }.count
        return Double(same) / Double(a.count)
    }

    func testPDFPageDimsWithBrightnessWithoutReloadOrMove() throws {
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'bookCard_' AND label CONTAINS 'Performance PDF'")).firstMatch
        XCTAssertTrue(card.waitForHittable(timeout: 30), "book card")
        card.tap()
        let container = app.descendants(matching: .any)["pdfReaderContainer"].firstMatch
        XCTAssertTrue(container.waitForExistence(timeout: 30))
        let loading = app.descendants(matching: .any)["pdfReaderLoading"].firstMatch
        XCTAssertTrue(loading.waitForNonExistence(timeout: 30), "the document finished loading")

        let bright = try lumaGrid()
        XCTAssertGreaterThan(paper(bright), 230, "the page is white at full brightness")

        edge(0.3).press(forDuration: 1.0, thenDragTo: edge(0.9))

        let deadline = Date().addingTimeInterval(20)
        var dim = try lumaGrid()
        while paper(dim) > 150, Date() < deadline { dim = try lumaGrid() }
        // Minimum factor is ~0.444 of the paper white.
        XCTAssertLessThan(paper(dim), 150, "the page is darker at minimum brightness")
        XCTAssertGreaterThan(paper(dim), 60, "the page is dim, not black")
        XCTAssertGreaterThan(sameLayout(bright, dim), 0.95, "the page did not move")
        XCTAssertFalse(loading.exists, "the document did not load again")
        XCTAssertTrue(container.exists)
    }
}
