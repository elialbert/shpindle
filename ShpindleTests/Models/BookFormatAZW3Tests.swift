// Purpose: Tests for BookFormat.azw3 — raw value, file extensions, importability,
// reader capabilities, and integration with importableFormats / CaseIterable.

import Testing
import Foundation
@testable import Shpindle

@Suite("BookFormat.azw3")
struct BookFormatAZW3Tests {

    // MARK: - Raw Value

    @Test("azw3 raw value is 'azw3'")
    func rawValueIsAZW3() {
        #expect(BookFormat.azw3.rawValue == "azw3")
    }

    // MARK: - File Extensions

    @Test("fileExtensions contains 'azw3'")
    func fileExtensionsContainsAZW3() {
        #expect(BookFormat.azw3.fileExtensions.contains("azw3"))
    }

    @Test("fileExtensions contains 'azw'")
    func fileExtensionsContainsAZW() {
        #expect(BookFormat.azw3.fileExtensions.contains("azw"))
    }

    @Test("fileExtensions contains 'mobi'")
    func fileExtensionsContainsMOBI() {
        #expect(BookFormat.azw3.fileExtensions.contains("mobi"))
    }

    @Test("fileExtensions contains 'prc'")
    func fileExtensionsContainsPRC() {
        #expect(BookFormat.azw3.fileExtensions.contains("prc"))
    }

    @Test("fileExtensions does not contain unrelated extensions")
    func fileExtensionsExcludesUnrelated() {
        let exts = BookFormat.azw3.fileExtensions
        #expect(!exts.contains("epub"))
        #expect(!exts.contains("pdf"))
        #expect(!exts.contains("txt"))
    }

    // MARK: - Importability

    @Test("azw3 is importable")
    func isImportableV1() {
        #expect(BookFormat.azw3.isImportableV1 == true)
    }

    @Test("importableFormats contains azw3")
    func importableFormatsContainsAZW3() {
        #expect(BookFormat.importableFormats.contains(.azw3))
    }

    // MARK: - CaseIterable

    @Test("allCases includes azw3")
    func allCasesIncludesAZW3() {
        #expect(BookFormat.allCases.contains(.azw3))
    }

    @Test("allCases count increases to 5 with azw3")
    func allCasesCountIsFive() {
        #expect(BookFormat.allCases.count == 5)
    }

    // MARK: - Codable Round-Trip

    @Test("azw3 survives JSON encode/decode round-trip")
    func codableRoundTrip() throws {
        let data = try JSONEncoder().encode(BookFormat.azw3)
        let decoded = try JSONDecoder().decode(BookFormat.self, from: data)
        #expect(decoded == .azw3)
    }

    @Test("azw3 raw value round-trip")
    func rawValueRoundTrip() {
        let raw = BookFormat.azw3.rawValue
        let restored = BookFormat(rawValue: raw)
        #expect(restored == .azw3)
    }

    // MARK: - No reader (task 0033)

    @Test("azw3 has no reader capabilities, EPUB-complexity flag included")
    func noCapabilities() {
        #expect(BookFormat.azw3.capabilities.isEmpty)
        #expect(FormatCapabilities.capabilities(for: .azw3, isComplexEPUB: true).isEmpty)
    }

    @Test("every Kindle extension is recognised, whatever its case")
    func kindleExtensions() {
        for ext in ["azw3", "azw", "mobi", "prc", "AZW3", "Mobi"] {
            #expect(BookFormat.isKindleExtension(ext), "\(ext)")
        }
        for ext in ["epub", "pdf", ""] {
            #expect(!BookFormat.isKindleExtension(ext), "\(ext)")
        }
    }
}
