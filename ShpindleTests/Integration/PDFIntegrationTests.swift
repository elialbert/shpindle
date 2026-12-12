// PDF reader position round-trip tests.

import Testing
import Foundation
@testable import Shpindle

// MARK: - Fixtures

private let pdfFP = DocumentFingerprint(
    contentSHA256: "pdf_integration_sha256_0000000000000000000000000000000000000000",
    fileByteCount: 100000,
    format: .pdf
)

// MARK: - Locator Round-Trip

@Suite("PDF Integration - Locator Round-Trip")
@MainActor
struct PDFLocatorRoundTripTests {

    @Test("PDF locator preserves page index through save/restore")
    func locatorPreservesPage() async {
        let positionStore = MockPositionStore()

        let vm = PDFReaderViewModel(
            bookFingerprint: pdfFP,
            positionStore: positionStore,
            deviceId: "test-device"
        )

        // Simulate opening and navigating to page 7
        vm.documentDidLoad(totalPages: 20)
        vm.pageDidChange(to: 7)

        // Close — this saves position
        await vm.close()

        // Verify the saved locator has the correct page
        let saved = await positionStore.position(forKey: pdfFP.canonicalKey)
        #expect(saved != nil)
        #expect(saved?.page == 7)
        #expect(saved?.totalProgression != nil)

        // Create a new ViewModel and restore
        let vm2 = PDFReaderViewModel(
            bookFingerprint: pdfFP,
            positionStore: positionStore,
            deviceId: "test-device"
        )

        vm2.documentDidLoad(totalPages: 20)
        let restoredPage = await vm2.restorePosition()

        #expect(restoredPage == 7)
    }

    @Test("PDF locator factory creates valid locators for various pages")
    func locatorFactoryVariousPages() {
        let pages = [0, 1, 5, 99, 999]
        for page in pages {
            let locator = LocatorFactory.pdf(
                fingerprint: pdfFP,
                page: page,
                totalProgression: Double(page) / 1000.0
            )
            #expect(locator != nil, "Failed for page \(page)")
            #expect(locator?.page == page)
        }
    }

    @Test("PDF locator factory rejects negative page")
    func locatorFactoryRejectsNegativePage() {
        let locator = LocatorFactory.pdf(
            fingerprint: pdfFP,
            page: -1,
            totalProgression: 0.0
        )
        #expect(locator == nil)
    }
}
