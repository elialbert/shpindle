// Purpose: Task 0165 review (PR #173 round 1). The open's placement hold, driven
// through the bridge coordinator with a real PDFView: a touch on any annotation
// PDFKit navigates with (a GoTo link or a named page action) releases it, and a
// correction that runs after the hold ended takes the page PDFKit shows.

#if canImport(UIKit)
import Testing
import PDFKit
import UIKit
@testable import Shpindle

@Suite("PDFViewBridge — placement hold (0165)")
@MainActor
struct PDFPlacementHoldBridgeTests {
    private let fingerprint = DocumentFingerprint(
        contentSHA256: String(repeating: "d", count: 64), fileByteCount: 10, format: .pdf)
    private static let linkBounds = CGRect(x: 40, y: 200, width: 120, height: 40)

    private struct Fixture {
        let pdfView: PDFView
        let window: UIWindow
        let coordinator: PDFViewBridge.Coordinator
        let viewModel: PDFReaderViewModel
        let document: PDFDocument
    }

    /// Four pages; page 1 carries one annotation at `linkBounds` with `action`.
    private func makeFixture(action: PDFAction?) throws -> Fixture {
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 400)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            for index in 0..<4 {
                context.beginPage()
                ("Page \(index + 1)" as NSString).draw(
                    at: CGPoint(x: 20, y: 40), withAttributes: [.font: UIFont.systemFont(ofSize: 14)])
            }
        }
        let document = try #require(PDFDocument(data: data))
        if let action {
            let link = PDFAnnotation(bounds: Self.linkBounds, forType: .link, withProperties: nil)
            link.action = action
            try #require(document.page(at: 0)).addAnnotation(link)
        }
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 800)
        let pdfView = PDFView(frame: window.bounds)
        pdfView.displayMode = .singlePageContinuous
        pdfView.autoScales = true
        pdfView.document = document
        window.addSubview(pdfView)
        window.isHidden = false
        window.layoutIfNeeded()

        let viewModel = PDFReaderViewModel(
            bookFingerprint: fingerprint, positionStore: MockPositionStore(), deviceId: "t")
        viewModel.documentDidLoad(totalPages: document.pageCount)
        let coordinator = PDFViewBridge.Coordinator()
        coordinator.pdfView = pdfView
        coordinator.viewModel = viewModel
        coordinator.didRestoreHighlights = true
        return Fixture(pdfView: pdfView, window: window, coordinator: coordinator,
                       viewModel: viewModel, document: document)
    }

    private func savedPage(_ index: Int) -> Shpindle.Locator {
        Shpindle.Locator(
            bookFingerprint: fingerprint, href: nil, progression: nil, totalProgression: nil, cfi: nil,
            page: index, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil)
    }

    /// The link's centre in the PDF view, where a touch lands on it.
    private func linkPoint(_ fixture: Fixture) throws -> CGPoint {
        let page = try #require(fixture.document.page(at: 0))
        return fixture.pdfView.convert(
            CGPoint(x: Self.linkBounds.midX, y: Self.linkBounds.midY), from: page)
    }

    @Test(arguments: [PDFActionNamedName.nextPage, .previousPage, .firstPage, .lastPage, .goBack, .goForward])
    func touchOnNamedPageActionReleasesTheHold(_ name: PDFActionNamedName) throws {
        let fixture = try makeFixture(action: PDFActionNamed(name: name))
        _ = fixture.viewModel.restorePosition(from: savedPage(2))
        #expect(fixture.viewModel.heldPlacementPage == 2)
        fixture.coordinator.noteTouch(at: try linkPoint(fixture))
        #expect(fixture.viewModel.heldPlacementPage == nil)
        // PDFKit follows it: that page is the reader's, not corrected back.
        #expect(fixture.viewModel.pageDidChange(to: 1) == nil)
        #expect(fixture.viewModel.currentPageIndex == 1)
    }

    @Test func touchOnGoToLinkReleasesTheHold() throws {
        let fixture = try makeFixture(action: nil)
        let target = try #require(fixture.document.page(at: 3))
        let page = try #require(fixture.document.page(at: 0))
        let link = PDFAnnotation(bounds: Self.linkBounds, forType: .link, withProperties: nil)
        link.action = PDFActionGoTo(destination: PDFDestination(page: target, at: .zero))
        page.addAnnotation(link)
        _ = fixture.viewModel.restorePosition(from: savedPage(2))
        fixture.coordinator.noteTouch(at: try linkPoint(fixture))
        #expect(fixture.viewModel.heldPlacementPage == nil)
    }

    @Test func touchOffAnyLinkOrOnANonNavigatingActionKeepsTheHold() throws {
        let fixture = try makeFixture(action: PDFActionNamed(name: .print))
        _ = fixture.viewModel.restorePosition(from: savedPage(2))
        fixture.coordinator.noteTouch(at: try linkPoint(fixture))
        #expect(fixture.viewModel.heldPlacementPage == 2)
        fixture.coordinator.noteTouch(at: CGPoint(x: 5, y: 5))
        #expect(fixture.viewModel.heldPlacementPage == 2)
    }

    /// PDFKit reports its first page while the placement is held: a
    /// correction is queued. The hold expires before it runs: the view model
    /// takes the page PDFKit shows instead of keeping the held one.
    @Test func correctionRunningAfterExpiryTakesTheVisiblePage() async throws {
        let fixture = try makeFixture(action: nil)
        fixture.viewModel.placementHold = .milliseconds(50)
        _ = fixture.viewModel.restorePosition(from: savedPage(2))
        let shown = try #require(fixture.pdfView.currentPage.map { fixture.document.index(for: $0) })
        #expect(shown != 2)
        #expect(fixture.viewModel.pageDidChange(to: shown) == 2)  // the queued correction
        #expect(fixture.viewModel.currentPageIndex == 2)
        try await Task.sleep(for: .milliseconds(300))
        #expect(fixture.viewModel.heldPlacementPage == nil)
        let placed = try #require(fixture.document.page(at: 2))
        fixture.coordinator.applyCorrection(to: placed, placed: 2, in: fixture.pdfView)
        #expect(fixture.viewModel.currentPageIndex == shown)
        #expect(fixture.pdfView.currentPage.map { fixture.document.index(for: $0) } == shown)
    }

    /// Within the hold the same correction moves PDFKit back and the view
    /// model stays on the placed page.
    @Test func correctionWithinTheHoldGoesBackToThePlacedPage() throws {
        let fixture = try makeFixture(action: nil)
        _ = fixture.viewModel.restorePosition(from: savedPage(2))
        let shown = try #require(fixture.pdfView.currentPage.map { fixture.document.index(for: $0) })
        #expect(fixture.viewModel.pageDidChange(to: shown) == 2)
        let placed = try #require(fixture.document.page(at: 2))
        fixture.coordinator.applyCorrection(to: placed, placed: 2, in: fixture.pdfView)
        fixture.window.layoutIfNeeded()
        #expect(fixture.viewModel.currentPageIndex == 2)
        #expect(fixture.pdfView.currentPage.map { fixture.document.index(for: $0) } == 2)
    }

    /// Through `reportCurrentPage` (the PDFKit notification path): a report
    /// of another page while held queues a correction and leaves the view
    /// model on the placed page.
    @Test func pageReportWhileHeldDoesNotMoveTheViewModel() throws {
        let fixture = try makeFixture(action: nil)
        _ = fixture.viewModel.restorePosition(from: savedPage(2))
        fixture.coordinator.reportCurrentPage()
        #expect(fixture.viewModel.currentPageIndex == 2)
        #expect(fixture.viewModel.heldPlacementPage == 2)
    }
}
#endif
