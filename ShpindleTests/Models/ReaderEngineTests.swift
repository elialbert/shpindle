// Purpose: Tests for ReaderEngine enum — the internal rendering-engine selector
// that replaces the user-visible ReadingMode toggle (feature #54 WI-1).
// Covers ReaderEngine.resolve(format:) for all 5 BookFormat cases plus
// Sendable / Hashable / CaseIterable conformance and raw-value stability.

import Testing
import Foundation
@testable import Shpindle

@Suite("ReaderEngine")
struct ReaderEngineTests {

    // MARK: - resolve(format:)

    @Test(arguments: [BookFormat.txt, .md])
    func resolve_retiredFormat_isUnsupported(format: BookFormat) {
        #expect(ReaderEngine.resolve(format: format) == .unsupported)
    }

    @Test func resolve_epub_isReadium() {
        #expect(ReaderEngine.resolve(format: .epub) == .epubReadium)
    }

    @Test func resolve_azw3_isUnsupportedKindle() {
        #expect(ReaderEngine.resolve(format: .azw3) == .unsupportedKindle)
    }

    @Test func resolve_pdf_isPDFKit() {
        #expect(ReaderEngine.resolve(format: .pdf) == .pdfKit)
    }

    /// Every BookFormat resolves to a non-nil engine — exhaustiveness guard.
    @Test func resolve_coversEveryBookFormat() {
        for format in BookFormat.allCases {
            let engine = ReaderEngine.resolve(format: format)
            // CaseIterable membership confirms it is a real enum case.
            #expect(ReaderEngine.allCases.contains(engine))
        }
    }

    // MARK: - CaseIterable

    @Test func caseIterable_hasFourCases() {
        // Three engines plus `.unsupported` for retired formats.
        #expect(ReaderEngine.allCases.count == 4)
    }

    @Test func caseIterable_containsAllExpectedCases() {
        let all = ReaderEngine.allCases
        #expect(all.contains(.unsupported))
        #expect(all.contains(.epubReadium))
        #expect(all.contains(.unsupportedKindle))
        #expect(all.contains(.pdfKit))
    }

    // MARK: - Raw values (stability contract)

    @Test func rawValues_areStable() {
        #expect(ReaderEngine.unsupported.rawValue == "unsupported")
        #expect(ReaderEngine.epubReadium.rawValue == "epubReadium")
        #expect(ReaderEngine.unsupportedKindle.rawValue == "unsupportedKindle")
        #expect(ReaderEngine.pdfKit.rawValue == "pdfKit")
    }

    @Test func initFromRawValue_roundTrips() {
        for engine in ReaderEngine.allCases {
            #expect(ReaderEngine(rawValue: engine.rawValue) == engine)
        }
        #expect(ReaderEngine(rawValue: "unknown") == nil)
        #expect(ReaderEngine(rawValue: "") == nil)
    }

    // MARK: - Hashable

    @Test func hashable_usableInSet() {
        var set = Set<ReaderEngine>()
        for engine in ReaderEngine.allCases {
            set.insert(engine)
        }
        set.insert(.pdfKit) // duplicate
        #expect(set.count == 4)
    }

    // MARK: - Sendable

    @Test func sendable_compiles() {
        let engine: ReaderEngine = .pdfKit
        let _: any Sendable = engine
        #expect(engine == .pdfKit)
    }
}
