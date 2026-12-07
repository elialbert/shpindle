// Purpose: Backup and restore leave retired TXT/Markdown books behind (task
// 0032): older backups that carry them restore without creating rows or files
// and without reporting a failure, and new backups don't include them.
// Kindle (AZW3) entries are not retired: they still restore (task 0033).

import Testing
import Foundation
import CryptoKit
@testable import vreader

@Suite("Retired TXT/Markdown formats — backup and restore")
struct RetiredFormatRestoreTests {

    private struct Book {
        let data: Data
        let entry: BackupLibraryEntry
        var key: String { entry.fingerprintKey }
    }

    private static func book(_ format: BookFormat) -> Book {
        // Unique bytes: preplant posts notifications keyed by fingerprint.
        let data = Data([0x50, 0x4B, 0x03, 0x04]) + Data(UUID().uuidString.utf8)
        let sha = Data(SHA256.hash(data: data)).map { String(format: "%02x", $0) }.joined()
        let bytes = Int64(data.count)
        return Book(data: data, entry: BackupLibraryEntry(
            fingerprintKey: "\(format.rawValue):\(sha):\(bytes)",
            format: format.rawValue,
            sha256: sha,
            byteCount: bytes,
            originalExtension: format.rawValue,
            title: "A \(format.rawValue) book",
            author: nil,
            addedAt: Date(timeIntervalSince1970: 1_700_000_000),
            lastOpenedAt: nil,
            blobPath: BlobPath.make(format: format, sha256: sha, byteCount: bytes)
        ))
    }

    private static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("retired-restore-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func resolver(in dir: URL) -> SandboxURLResolver {
        { key, ext in
            dir.appendingPathComponent(key.replacingOccurrences(of: ":", with: "_"))
                .appendingPathExtension(ext)
        }
    }

    private static func manifestData(_ books: [Book]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(
            BackupLibraryManifestEnvelope(schemaVersion: 1, books: books.map(\.entry))
        )
    }

    private static func record(_ book: Book, fileState: BookFileState) throws -> BookRecord {
        let fingerprint = try #require(DocumentFingerprint(canonicalKey: book.key))
        return BookRecord(
            fingerprintKey: book.key,
            title: "T",
            author: nil,
            coverImagePath: nil,
            fingerprint: fingerprint,
            provenance: ImportProvenance(source: .restore, importedAt: Date(), originalURLBookmarkData: nil),
            detectedEncoding: nil,
            addedAt: Date(),
            originalExtension: book.entry.originalExtension,
            lastOpenedAt: nil,
            fileState: fileState,
            blobPath: book.entry.blobPath
        )
    }

    // MARK: - Restore

    @Test func catalogOffersOnlyImportableBooks() throws {
        let epub = Self.book(.epub)
        let kindle = Self.book(.azw3)
        let zip = try ZIPWriter.createArchive(entries: [
            ZIPWriter.Entry(
                name: "library-manifest.json",
                data: try Self.manifestData([Self.book(.txt), epub, Self.book(.md), kindle])
            )
        ])

        let entries = try RemoteBookCatalog.loadEntries(fromBackupZIP: zip)

        #expect(entries.map(\.fingerprintKey) == [epub.key, kindle.key])
    }

    @Test func selectiveRestoreSkipsRetiredEntries_selectedOrNot() async throws {
        let selectedEPUB = Self.book(.epub)
        let remoteEPUB = Self.book(.epub)
        let selectedTXT = Self.book(.txt)
        let remoteMD = Self.book(.md)
        let remoteKindle = Self.book(.azw3)

        let blobs = SelectiveRestoreCoordinatorTests.StubBlobReader()
        for book in [selectedEPUB, selectedTXT] {
            await blobs.setBlob(book.data, at: book.entry.blobPath)
        }
        let persistence = try CollectionTestHelper.makePersistence()
        let sandbox = try Self.makeTempDir()
        let coordinator = SelectiveRestoreCoordinator(
            materializer: BookFileMaterializer(
                blobStore: blobs,
                importer: BookImporter(persistence: persistence, sandboxBooksDirectory: sandbox),
                tempDirectory: try Self.makeTempDir(),
                resolveSandboxURL: Self.resolver(in: sandbox)
            ),
            persistence: persistence,
            dataRestorer: SelectiveRestoreCoordinatorTests.RecordingDataRestorer()
        )

        let summary = try await coordinator.restoreSelectively(
            manifest: [selectedEPUB, remoteEPUB, selectedTXT, remoteMD, remoteKindle].map(\.entry),
            selectedKeys: [selectedEPUB.key, selectedTXT.key],
            metadataSections: SelectiveRestoreMetadataSections(),
            progress: { _ in }
        )

        #expect(summary.materialized.map(\.entry.fingerprintKey) == [selectedEPUB.key])
        #expect(summary.materialized.filter { !$0.isSuccess }.isEmpty)
        #expect(Set(summary.remoteOnlyPreplantedKeys) == [remoteEPUB.key, remoteKindle.key])
        let rows = try await persistence.fetchAllLibraryBooks().map(\.fingerprintKey)
        #expect(Set(rows) == [selectedEPUB.key, remoteEPUB.key, remoteKindle.key])
    }

    @Test func fullRestoreOfOlderBackupSucceedsWithoutRetiredBooks() async throws {
        let books = [Self.book(.epub), Self.book(.txt), Self.book(.md), Self.book(.azw3)]

        // Build the "older backup" by uploading a manifest with all of them.
        let transport = MockWebDAVTransport()
        let source = try Self.makeTempDir()
        for book in books {
            try book.data.write(to: Self.resolver(in: source)(book.key, book.entry.originalExtension))
        }
        _ = try await WebDAVProvider(
            transport: transport,
            dataCollector: WebDAVProviderBackupWithManifestTests.StubCollector(
                manifestEntries: books.map(\.entry)
            ),
            dataRestorer: WebDAVProviderBackupWithManifestTests.NoopRestorer(),
            deviceName: "TestDevice",
            appVersion: "test",
            sandboxResolver: Self.resolver(in: source)
        ).backup { _ in }

        let persistence = MockPersistenceActor()
        let sandbox = try Self.makeTempDir()
        let provider = WebDAVProvider(
            transport: transport,
            dataCollector: WebDAVProviderBackupWithManifestTests.StubCollector(manifestEntries: []),
            dataRestorer: WebDAVProviderBackupWithManifestTests.NoopRestorer(),
            deviceName: "TestDevice",
            appVersion: "test",
            sandboxResolver: Self.resolver(in: sandbox),
            bookImporter: BookImporter(persistence: persistence, sandboxBooksDirectory: sandbox),
            materializeTempDirectory: try Self.makeTempDir()
        )
        let backupId = try #require(try await provider.listBackups().first?.id)

        // Throws `restorePartiallyFailed` if a retired entry is attempted.
        try await provider.restore(backupId: backupId) { _ in }

        #expect(await persistence.book(forKey: books[0].key) != nil)
        #expect(await persistence.book(forKey: books[1].key) == nil)
        #expect(await persistence.book(forKey: books[2].key) == nil)
        #expect(await persistence.book(forKey: books[3].key) != nil)
    }

    // MARK: - Lazy download

    @Test(arguments: [BookFormat.txt, .md])
    func lazyDownloadRefusesRetiredFormat(_ format: BookFormat) async throws {
        let book = Self.book(format)
        let persistence = try CollectionTestHelper.makePersistence()
        // A row preplanted before the format was retired.
        _ = try await persistence.insertBook(try Self.record(book, fileState: .remoteOnly))
        let staged = try Self.makeTempDir().appendingPathComponent("staged.\(format.rawValue)")
        try book.data.write(to: staged)
        let resolve = Self.resolver(in: try Self.makeTempDir())
        let finalizer = LazyDownloadFinalizer(persistence: persistence, canonicalURLResolver: resolve)
        let meta = LazyDownloadTaskMeta(
            fingerprintKey: book.key,
            blobPath: book.entry.blobPath,
            expectedSHA256: book.entry.sha256,
            expectedByteCount: book.entry.byteCount,
            originalExtension: book.entry.originalExtension
        )

        await #expect(throws: LazyDownloadFinalizer.Failure.unsupportedFormat) {
            try await finalizer.finalize(stagedURL: staged, meta: meta)
        }

        let canonical = resolve(book.key, book.entry.originalExtension)
        #expect(!FileManager.default.fileExists(atPath: canonical.path))
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        let localBefore = try await persistence.fingerprintKeys(withFileState: .local)
        #expect(localBefore.isEmpty)

        // The reconcile path must not promote a file already on disk either.
        try FileManager.default.createDirectory(
            at: canonical.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try book.data.write(to: canonical)
        let promoted = await finalizer.tryPromoteFromDisk(
            fingerprintKey: book.key,
            expectedSHA: book.entry.sha256,
            candidateExtensions: [book.entry.originalExtension]
        )
        #expect(promoted == nil)
        let localAfter = try await persistence.fingerprintKeys(withFileState: .local)
        #expect(localAfter.isEmpty)
    }

    // MARK: - Backup

    @Test func newBackupManifestLeavesRetiredBooksOut() async throws {
        let epub = Self.book(.epub)
        let persistence = try CollectionTestHelper.makePersistence()
        for book in [epub, Self.book(.txt), Self.book(.md)] {
            _ = try await persistence.insertBook(try Self.record(book, fileState: .local))
        }
        let collector = BackupDataCollector(
            persistence: persistence,
            perBookSettingsBaseURL: try Self.makeTempDir()
        )

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let envelope = try decoder.decode(
            BackupLibraryManifestEnvelope.self,
            from: try await collector.collectLibraryManifest()
        )

        #expect(envelope.books.map(\.fingerprintKey) == [epub.key])
    }
}
