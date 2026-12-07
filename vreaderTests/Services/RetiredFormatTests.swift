// Purpose: Regression tests for the retired TXT and Markdown formats (task
// 0032). Importing one is refused; a txt/md book already in the library still
// loads, routes to the unsupported view, and can be deleted.

import Testing
import Foundation
import SwiftData
@testable import vreader

@Suite("Retired TXT/Markdown formats")
struct RetiredFormatTests {

    @Test(arguments: ["txt", "md", "markdown", "TXT"])
    func importIsRefused(ext: String) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("retired-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("book.\(ext)")
        try Data("# Title\n\nPlain prose.".utf8).write(to: source)
        let persistence = MockPersistenceActor()
        let sandbox = root.appendingPathComponent("sandbox", isDirectory: true)
        let importer = BookImporter(persistence: persistence, sandboxBooksDirectory: sandbox)

        await #expect(throws: ImportError.unsupportedFormat(ext.lowercased())) {
            _ = try await importer.importFile(at: source, source: .filesApp)
        }
        let copied = (try? FileManager.default.contentsOfDirectory(atPath: sandbox.path)) ?? []
        #expect(copied.isEmpty)
    }

    @Test(arguments: [BookFormat.txt, .md])
    func existingEntryLoadsAsUnsupportedAndCanBeDeleted(format: BookFormat) async throws {
        let container = try ModelContainer(
            for: Schema(SchemaV11.models),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        let persistence = PersistenceActor(modelContainer: container)
        let fingerprint = DocumentFingerprint(
            contentSHA256: String(repeating: "b", count: 64),
            fileByteCount: 128,
            format: format
        )
        _ = try await persistence.insertBook(BookRecord(
            fingerprintKey: fingerprint.canonicalKey,
            title: "Old Book",
            author: nil,
            coverImagePath: nil,
            fingerprint: fingerprint,
            provenance: ImportProvenance(source: .filesApp, importedAt: Date(), originalURLBookmarkData: nil),
            detectedEncoding: "utf-8",
            addedAt: Date()
        ))

        let item = try #require(try await persistence.fetchAllLibraryBooks().first)
        let stored = try #require(BookFormat(rawValue: item.format))
        #expect(stored == format)
        #expect(ReaderEngine.resolve(format: stored) == .unsupported)
        #expect(stored.capabilities.isEmpty)

        try await persistence.deleteBook(fingerprintKey: item.fingerprintKey)
        #expect(try await persistence.fetchAllLibraryBooks().isEmpty)
    }
}
