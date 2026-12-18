// Purpose: Task 0233 — a PDF highlight is saved with the selection's own page, and a
// note is trimmed before it is stored.
//
// @coordinates-with: PDFReaderViewModel.swift, PDFReaderContainerView+Highlights.swift

#if canImport(UIKit)
import Foundation
import CoreGraphics
import Testing
@testable import Shpindle

@MainActor
struct PDFHighlightLocatorTests {
    private let fingerprint = DocumentFingerprint(
        contentSHA256: String(repeating: "f", count: 64), fileByteCount: 10, format: .pdf)

    private func makeViewModel(totalPages: Int, currentPage: Int) -> PDFReaderViewModel {
        let vm = PDFReaderViewModel(bookFingerprint: fingerprint, positionStore: MockPositionStore(), deviceId: "t")
        vm.documentDidLoad(totalPages: totalPages)
        vm.navigate(to: currentPage)
        return vm
    }

    @Test func locatorUsesTheSelectionsPageNotThePageInView() {
        let vm = makeViewModel(totalPages: 11, currentPage: 3)
        let anchor = AnnotationAnchor.pdf(page: 4, rects: [CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.05)])
        let locator = vm.makeLocator(for: anchor)
        #expect(locator.page == 4)
        #expect(locator.totalProgression == 0.4)
        #expect(vm.makeCurrentLocator().page == 3)
    }

    @Test func locatorFallsBackToTheCurrentPageForAnOutOfRangeAnchor() {
        let vm = makeViewModel(totalPages: 5, currentPage: 2)
        #expect(vm.makeLocator(for: .pdf(page: 9, rects: [])).page == 2)
        #expect(vm.makeLocator(for: .pdf(page: -1, rects: [])).page == 2)
        let text = AnnotationAnchor.text(sourceUnitId: "u", startUTF16: 0, endUTF16: 1)
        #expect(vm.makeLocator(for: text).page == 2)
    }

    @Test func locatorOnASinglePageBook() {
        let vm = makeViewModel(totalPages: 1, currentPage: 0)
        let locator = vm.makeLocator(for: .pdf(page: 0, rects: []))
        #expect(locator.page == 0)
        #expect(locator.totalProgression == 0)
    }

    @Test func noteIsTrimmedAndEmptyBecomesNil() {
        #expect(PDFReaderContainerView.normalizedNote("  hello \n") == "hello")
        #expect(PDFReaderContainerView.normalizedNote("   \n\t") == nil)
        #expect(PDFReaderContainerView.normalizedNote("") == nil)
    }
}
#endif
