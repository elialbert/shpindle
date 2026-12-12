// Purpose: Behavioral tests for ReaderEngine dispatch and canonical
// fingerprint format routing.

import Testing
import Foundation
@testable import Shpindle

@Suite("ReaderEngine dispatch")
struct ReaderContainerViewEngineDispatchTests {

    @Test func everyBookFormatResolvesToItsExpectedEngine() {
        let expected: [BookFormat: ReaderEngine] = [
            .txt:  .unsupported,
            .md:   .unsupported,
            .epub: .epubReadium,
            .azw3: .unsupportedKindle,
            .pdf:  .pdfKit
        ]
        for format in BookFormat.allCases {
            #expect(
                ReaderEngine.resolve(format: format) == expected[format],
                "BookFormat.\(format.rawValue) must resolve to \(String(describing: expected[format]))"
            )
        }
    }

    @Test func engineResolutionIsTotalOverBookFormat() {
        for format in BookFormat.allCases {
            let engine = ReaderEngine.resolve(format: format)
            #expect(ReaderEngine.allCases.contains(engine))
        }
    }

    @Test func canonicalFingerprintRoundTripPreservesEngineRouting() throws {
        let sha = String(repeating: "a", count: 64)
        for format in BookFormat.allCases {
            let key = "\(format.rawValue):\(sha):1024"
            let fingerprint = try #require(DocumentFingerprint(canonicalKey: key))
            #expect(fingerprint.format == format)
            #expect(ReaderEngine.resolve(format: fingerprint.format) == ReaderEngine.resolve(format: format))
        }
    }

    @Test func onlyBooksWithoutAReaderShowTheSystemNavigationBar() {
        let withoutReader: Set<BookFormat> = [.txt, .md, .azw3]
        for format in BookFormat.allCases {
            #expect(
                ReaderContainerView.showsSystemNavigationBar(format: format)
                    == withoutReader.contains(format),
                "BookFormat.\(format.rawValue)"
            )
        }
    }
}
