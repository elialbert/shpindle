// Purpose: Tests for BookImporter persisting the source URL's pathExtension into
// the new Book.originalExtension field. Feature #46 WI-0a — required so that
// when a backup ZIP later restores a book, the materializer can write the blob
// to a temp file with the correct extension (e.g. ".mobi" for MOBI books that
// import as canonical .azw3 format).
//
// @coordinates-with: vreader/Services/BookImporter.swift,
//   vreader/Models/Book.swift, vreader/Services/PersistenceActor.swift

import Testing
import Foundation
@testable import vreader

@Suite("BookImporter — originalExtension (feature #46 WI-0a)")
struct BookImporterOriginalExtensionTests {

    // MARK: - Helpers

    private func makeTempFile(suffix: String, content: Data = Data([0x50, 0x4B, 0x03, 0x04])) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
        let url = dir.appendingPathComponent("test_\(UUID().uuidString)\(suffix)")
        try content.write(to: url)
        return url
    }

    private func makeSandboxDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sandbox_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeImporter() async throws -> (BookImporter, MockPersistenceActor, URL) {
        let mock = MockPersistenceActor()
        let sandbox = try makeSandboxDir()
        return (
            BookImporter(persistence: mock, sandboxBooksDirectory: sandbox),
            mock,
            sandbox
        )
    }

    // MARK: - Standard formats — extension matches canonical

    @Test func importEpub_persistsEpubExtension() async throws {
        let fileURL = try makeTempFile(suffix: ".epub")
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let (importer, mock, _) = try await makeImporter()
        let result = try await importer.importFile(at: fileURL, source: .filesApp)

        let stored = await mock.book(forKey: result.fingerprintKey)
        #expect(stored?.originalExtension == "epub")
    }

    @Test func importPdf_persistsPdfExtension() async throws {
        let fileURL = try makeTempFile(suffix: ".pdf", content: Data("%PDF-1.4 fake".utf8))
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let (importer, mock, _) = try await makeImporter()
        let result = try await importer.importFile(at: fileURL, source: .filesApp)

        let stored = await mock.book(forKey: result.fingerprintKey)
        #expect(stored?.originalExtension == "pdf")
    }

    // MARK: - MOBI under canonical .azw3 — extension preservation is the WHOLE point

    // MARK: - Case normalization

    @Test func importUppercaseExtension_lowercasesIt() async throws {
        // Filesystems may surface uppercase extensions. The blob path layout is
        // case-sensitive on most servers, so we normalize to lowercase here so
        // dedupe-by-fingerprint at upload time is deterministic.
        let fileURL = try makeTempFile(suffix: ".EPUB")
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let (importer, mock, _) = try await makeImporter()
        let result = try await importer.importFile(at: fileURL, source: .filesApp)

        let stored = await mock.book(forKey: result.fingerprintKey)
        #expect(stored?.originalExtension == "epub")
    }

    // MARK: - Re-import preserves first observed extension

    // MARK: - Multi-dot filename takes only last extension

    @Test func multiDotFilename_takesOnlyLastExtension() async throws {
        // Path("book.v1.EPUB").pathExtension == "EPUB" (only the last segment).
        // After lowercasing → "epub". Confirms standard URL behavior.
        let dir = FileManager.default.temporaryDirectory
        let url = dir.appendingPathComponent("book.v1.EPUB")
        try Data([0x50, 0x4B, 0x03, 0x04]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let (importer, mock, _) = try await makeImporter()
        let result = try await importer.importFile(at: url, source: .filesApp)

        let stored = await mock.book(forKey: result.fingerprintKey)
        #expect(stored?.originalExtension == "epub")
    }
}
