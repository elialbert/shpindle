// Purpose: Tests for DebugPositionResolver — pure parser that turns
// `?position=<value>` strings into typed DebugPosition values per book
// format. Feature #49 WI-7a.

#if DEBUG

import XCTest
@testable import Shpindle

final class DebugPositionResolverTests: XCTestCase {

    // MARK: - Retired formats (TXT / MD)

    func test_resolve_retiredFormats_throwFormatUnsupported() {
        for format in ["txt", "md"] {
            XCTAssertThrowsError(try DebugPositionResolver.resolve("0", format: format)) { error in
                guard case DebugPositionResolverError.formatUnsupported = error else {
                    XCTFail("expected formatUnsupported, got \(error)")
                    return
                }
            }
        }
    }

    // MARK: - EPUB (CFI)

    func test_resolve_epub_cfiString_returnsEpubCFI() throws {
        let cfi = "epubcfi(/6/4!/4/1:0)"
        let pos = try DebugPositionResolver.resolve(cfi, format: "epub")
        XCTAssertEqual(pos, .epubCFI(cfi))
    }

    func test_resolve_epub_emptyString_throws() {
        XCTAssertThrowsError(try DebugPositionResolver.resolve("", format: "epub"))
    }

    // MARK: - AZW3 (no reader, task 0033)

    func test_resolve_azw3_throwsFormatUnsupported() {
        XCTAssertThrowsError(try DebugPositionResolver.resolve("epubcfi(/6/12!/4/3)", format: "azw3")) {
            XCTAssertEqual($0 as? DebugPositionResolverError, .formatUnsupported(format: "azw3"))
        }
    }

    // MARK: - PDF (1-based page)

    func test_resolve_pdf_validPage_returnsPdfPage() throws {
        let pos = try DebugPositionResolver.resolve("3", format: "pdf")
        XCTAssertEqual(pos, .pdfPage(3))
    }

    func test_resolve_pdf_pageZero_throws() {
        XCTAssertThrowsError(try DebugPositionResolver.resolve("0", format: "pdf")) { error in
            guard case DebugPositionResolverError.invalidPositionForFormat = error else {
                XCTFail("expected invalidPositionForFormat, got \(error)")
                return
            }
        }
    }

    func test_resolve_pdf_negativePage_throws() {
        XCTAssertThrowsError(try DebugPositionResolver.resolve("-1", format: "pdf"))
    }

    // MARK: - Unknown format

    func test_resolve_unknownFormat_throws() {
        XCTAssertThrowsError(try DebugPositionResolver.resolve("anything", format: "xyz")) { error in
            guard case DebugPositionResolverError.unknownFormat(let f) = error else {
                XCTFail("expected unknownFormat, got \(error)")
                return
            }
            XCTAssertEqual(f, "xyz")
        }
    }

    // MARK: - Case insensitivity

    func test_resolve_uppercaseFormat_normalizesToLowercase() throws {
        let pos = try DebugPositionResolver.resolve("42", format: "PDF")
        XCTAssertEqual(pos, .pdfPage(42))
    }

    // MARK: - Locator conversion (Bug #257)
    //
    // The seek dispatch in `RealDebugBridgeContext.open` reuses the production
    // navigation path (`.readerNavigateToLocator` carrying a `Locator`). The
    // typed `DebugPosition` → `Locator` mapping lives on `DebugPosition` so it
    // is unit-testable without an active reader.

    private func makeFingerprint(_ format: BookFormat) -> DocumentFingerprint {
        DocumentFingerprint(
            contentSHA256: String(repeating: "a", count: 64),
            fileByteCount: 4096,
            format: format
        )
    }

    func test_locator_pdfPage_buildsPageLocator() {
        let fp = makeFingerprint(.pdf)
        let locator = DebugPosition.pdfPage(3).locator(bookFingerprint: fp)
        // Locator.page is 0-based (PDFKit index); DebugPosition.pdfPage is the
        // 1-based URL value, so the converter subtracts 1.
        XCTAssertEqual(locator?.page, 2)
        XCTAssertNil(locator?.charOffsetUTF16)
        XCTAssertNil(locator?.cfi)
        XCTAssertNil(locator?.href)
    }

    func test_locator_epubCFI_buildsCFILocator() {
        let fp = makeFingerprint(.epub)
        let cfi = "epubcfi(/6/4!/4/1:0)"
        let locator = DebugPosition.epubCFI(cfi).locator(bookFingerprint: fp)
        XCTAssertEqual(locator?.cfi, cfi)
        XCTAssertNil(locator?.charOffsetUTF16)
        XCTAssertNil(locator?.page)
    }

}

#endif
