// Task 0170: in the Dark theme a PDF page dims with the screen like an EPUB page.
// Brightness starts at 1.0 (DEBUG fake; the simulator ignores real writes) and
// is slid down with the edge gesture, as on a phone. The page must get darker
// while staying where it is and without the document loading again.

import XCTest

@MainActor
final class ReaderRenderPDFLowLightTests: XCTestCase {
    private var app: XCUIApplication!
    private var logURL: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        logURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdf-low-light-\(UUID().uuidString).jsonl")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        app = XCUIApplication()
        app.launchEnvironment["SHPINDLE_RENDER_LOG"] = logURL.path
        app.launchArguments = ["--uitesting", "--seed-reader-render", "--perf-seed-pdf"]
        app.launchEnvironment["EDGE_BRIGHTNESS_FAKE"] = "1.0"
        app.launch()
    }

    override func tearDown() async throws {
        app?.terminate()
        if let logURL { try? FileManager.default.removeItem(at: logURL) }
    }

    /// What the app reported about the PDF view (`PDFRenderRecorder`): the document
    /// (1 = the first one loaded; a reload makes it 2), the page index, the scroll
    /// offset and the zoom. A line is written only when one of them changes.
    private struct PDFState: Equatable {
        let doc: Int, page: Int, offsetY: Double, scale: Double
    }

    private func states() -> [PDFState] {
        guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  json["event"] as? String == "pdf",
                  let doc = json["doc"] as? Int, let page = json["page"] as? Int,
                  let offsetY = json["offsetY"] as? Double, let scale = json["scale"] as? Double
            else { return nil }
            return PDFState(doc: doc, page: page, offsetY: offsetY, scale: scale)
        }
    }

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

        // The view has settled once the recorder stops reporting changes.
        var settled = states()
        for _ in 0..<20 {
            Thread.sleep(forTimeInterval: 0.25)
            let now = states()
            if !now.isEmpty, now.count == settled.count { break }
            settled = now
        }
        let baseline = try XCTUnwrap(states().last, "the app reported the PDF view's state")
        let linesBefore = states().count
        XCTAssertEqual(baseline.doc, 1, "one document loaded so far")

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

        // Across the whole gesture the app reported the same document (so no reload),
        // the same page and zoom, and a scroll offset within a few points (a
        // layout pass may nudge it by a few points; moving a page is hundreds).
        for state in states().dropFirst(linesBefore) {
            XCTAssertEqual(state.doc, baseline.doc, "no reload: \(state) vs \(baseline)")
            XCTAssertEqual(state.page, baseline.page, "same page: \(state) vs \(baseline)")
            XCTAssertEqual(state.scale, baseline.scale, accuracy: 0.001, "same zoom: \(state) vs \(baseline)")
            XCTAssertEqual(state.offsetY, baseline.offsetY, accuracy: 10, "same viewport: \(state) vs \(baseline)")
        }
        XCTAssertTrue(container.exists)
    }
}
