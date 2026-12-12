// Purpose: PR #126 review — a seek to the page the reader last sought must
// navigate again after the reader scrolled away. Drives the bridge's
// page-request step with a real PDFView and checks the page it displays.

#if canImport(UIKit)
import Testing
import PDFKit
import UIKit
@testable import Shpindle

@Suite("PDFViewBridge — page requests")
@MainActor
struct PDFViewBridgePageRequestTests {
    private func makeView(pages: Int = 20) throws -> (PDFView, UIWindow) {
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 400)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            for page in 1...pages {
                context.beginPage()
                ("Page \(page)" as NSString).draw(at: CGPoint(x: 20, y: 20), withAttributes: nil)
            }
        }
        let document = try #require(PDFDocument(data: data))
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
        return (pdfView, window)
    }

    private func shownPage(_ pdfView: PDFView) -> Int? {
        pdfView.currentPage.flatMap { pdfView.document?.index(for: $0) }
    }

    /// Seek to N, scroll to M, seek to N again: the PDF must show N.
    @Test func repeatedSeekToTheSamePageNavigatesAgain() throws {
        let (pdfView, window) = try makeView()
        defer { window.isHidden = true }
        var last: PDFPageRequest?
        last = PDFViewBridge.applyPageRequest(PDFPageRequest(page: 5), to: pdfView, last: last)
        #expect(shownPage(pdfView) == 5)

        pdfView.go(to: try #require(pdfView.document?.page(at: 12)))  // the reader scrolls on
        #expect(shownPage(pdfView) == 12)

        last = PDFViewBridge.applyPageRequest(PDFPageRequest(page: 5), to: pdfView, last: last)
        #expect(shownPage(pdfView) == 5)
    }

    /// An unrelated re-render passes the same request again: no navigation,
    /// so the reader's own scrolling is not undone.
    @Test func reAppliedRequestDoesNotMoveTheReader() throws {
        let (pdfView, window) = try makeView()
        defer { window.isHidden = true }
        let request = PDFPageRequest(page: 5)
        let last = PDFViewBridge.applyPageRequest(request, to: pdfView, last: nil)
        pdfView.go(to: try #require(pdfView.document?.page(at: 12)))
        #expect(PDFViewBridge.applyPageRequest(request, to: pdfView, last: last) == request)
        #expect(shownPage(pdfView) == 12)
    }

    @Test func outOfRangeRequestIsIgnored() throws {
        let (pdfView, window) = try makeView(pages: 3)
        defer { window.isHidden = true }
        pdfView.go(to: try #require(pdfView.document?.page(at: 1)))
        _ = PDFViewBridge.applyPageRequest(PDFPageRequest(page: 7), to: pdfView, last: nil)
        #expect(shownPage(pdfView) == 1)
    }
}
#endif
