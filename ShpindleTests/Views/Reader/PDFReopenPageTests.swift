// Task 0047: reopening a PDF lands on the page it was left on. Hosts the real
// PDF reader in a window of a chosen size.

#if canImport(UIKit)
import XCTest
import SwiftUI
import PDFKit
@testable import Shpindle

@MainActor
final class PDFReopenPageTests: XCTestCase {

    func testReopeningRepeatedlyLandsOnTheSamePage() async throws {
        let url = try XCTUnwrap(Bundle.main.url(
            forResource: "multi-page-pdf", withExtension: "pdf", subdirectory: "DebugFixtures"))
        let fingerprint = DocumentFingerprint(
            contentSHA256: String(repeating: "47", count: 32), fileByteCount: 1, format: .pdf)
        let store = MockPositionStore()
        let lastPage = try XCTUnwrap(PDFDocument(url: url)).pageCount - 1
        XCTAssertGreaterThan(lastPage, 1)

        for height in [CGFloat(600), 874] {
            // A middle page, scrolled to its top and then part of the way down.
            for scroll in [CGFloat(0), 120] {
                let target = max(1, lastPage / 2)
                let first = try await Reader(url: url, fingerprint: fingerprint, store: store, height: height)
                try await first.read(toPage: target, thenScroll: scroll)
                let left = first.pageOnScreen
                await first.close()

                for reopen in 1...3 {
                    let reader = try await Reader(url: url, fingerprint: fingerprint, store: store, height: height)
                    let message = "height \(height), scroll \(scroll), reopen \(reopen)"
                    XCTAssertEqual(reader.pageOnScreen, left, message)
                    XCTAssertEqual(reader.viewModel.currentPageIndex, left, message)
                    await reader.close()
                }
            }
        }
    }
}

@MainActor
private final class Reader {
    let viewModel: PDFReaderViewModel
    private let window: UIWindow
    private var pdfView: PDFView?

    var pageOnScreen: Int {
        guard let pdfView, let document = pdfView.document, let page = pdfView.currentPage else { return -1 }
        return document.index(for: page)
    }

    init(url: URL, fingerprint: DocumentFingerprint, store: MockPositionStore, height: CGFloat) async throws {
        viewModel = PDFReaderViewModel(bookFingerprint: fingerprint, positionStore: store, deviceId: "test")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: height)
        window.rootViewController = UIHostingController(
            rootView: PDFReaderContainerView(fileURL: url, viewModel: viewModel))
        window.isHidden = false
        for _ in 0..<40 where pdfView?.document == nil {
            try await Task.sleep(nanoseconds: 250_000_000)
            pdfView = Self.find(in: window)
        }
        XCTAssertNotNil(pdfView?.document, "the PDF never loaded")
        try await Task.sleep(nanoseconds: 1_500_000_000)
    }

    func read(toPage index: Int, thenScroll distance: CGFloat) async throws {
        let view = try XCTUnwrap(pdfView)
        view.go(to: try XCTUnwrap(view.document?.page(at: index)))
        try await Task.sleep(nanoseconds: 500_000_000)
        if distance > 0, let scroll = Self.find(UIScrollView.self, in: view) {
            scroll.contentOffset.y += distance
        }
        try await Task.sleep(nanoseconds: 500_000_000)
    }

    func close() async {
        await viewModel.close()
        window.isHidden = true
        window.rootViewController = nil
        try? await Task.sleep(nanoseconds: 500_000_000)
    }

    private static func find(in view: UIView) -> PDFView? { find(PDFView.self, in: view) }

    private static func find<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
        if let match = view as? T { return match }
        return view.subviews.lazy.compactMap { find(type, in: $0) }.first
    }
}
#endif
