// Purpose: Tests for the optional series fields on Book.

import Testing
import Foundation
@testable import Shpindle

@Suite("Book Series Fields")
struct BookSeriesFieldTests {

    static let sampleFP = DocumentFingerprint(
        contentSHA256: "abc123def456abc123def456abc123def456abc123def456abc123def456abcd",
        fileByteCount: 1_048_576,
        format: .epub
    )

    static let sampleProvenance = ImportProvenance(
        source: .filesApp,
        importedAt: Date(timeIntervalSince1970: 1_700_000_000),
        originalURLBookmarkData: nil
    )

    @Test("seriesName and seriesIndex default to nil")
    func seriesFieldsDefaultNil() {
        let book = Book(
            fingerprint: Self.sampleFP,
            title: "Test",
            provenance: Self.sampleProvenance
        )
        #expect(book.seriesName == nil)
        #expect(book.seriesIndex == nil)
    }

    @Test("seriesName and seriesIndex can be set")
    func seriesFieldsCanBeSet() {
        let book = Book(
            fingerprint: Self.sampleFP,
            title: "Test",
            provenance: Self.sampleProvenance
        )
        book.seriesName = "Lord of the Rings"
        book.seriesIndex = 1
        #expect(book.seriesName == "Lord of the Rings")
        #expect(book.seriesIndex == 1)
    }
}
