// Task 0180: the locator the Readium EPUB host posts on `.readerPositionDidChange`
// carries the book-wide progression. It used to be nil for every Readium EPUB,
// so the reading-session recorder dropped every EPUB session and "Mark as
// finished?" never showed.
//
// @coordinates-with: ReadiumEPUBHost+SpineParser.swift, ReaderContainerView+ReadingSessions.swift

#if canImport(UIKit)
import Testing
import Foundation
import ReadiumShared
@testable import Shpindle

@Suite("Readium host - posted locator")
@MainActor
struct ReadiumShpindleLocatorTests {
    private let fingerprint = DocumentFingerprint(
        contentSHA256: String(repeating: "a", count: 64), fileByteCount: 10, format: .epub
    )
    private let relocate = ReadiumShared.Locator(
        href: RelativeURL(path: "OEBPS/ch3.xhtml")!, mediaType: .xhtml,
        locations: .init(progression: 0.5, totalProgression: 0.42)
    )

    @Test("The relocate's total progression is carried over")
    func carriesTotalProgression() {
        let locator = ReadiumEPUBHost.shpindleLocator(
            from: relocate, lastKnown: nil, fingerprint: fingerprint, spineHrefs: ["OEBPS/ch3.xhtml"]
        )
        #expect(locator?.totalProgression == 0.42)
        #expect(locator?.progression == 0.5)
        #expect(locator?.href == "OEBPS/ch3.xhtml")
    }

    @Test("Without a relocate, the last known one supplies it")
    func fallsBackToLastKnown() {
        let locator = ReadiumEPUBHost.shpindleLocator(
            from: nil, lastKnown: relocate, fingerprint: fingerprint, spineHrefs: ["OEBPS/ch3.xhtml"]
        )
        #expect(locator?.totalProgression == 0.42)
    }
}
#endif
