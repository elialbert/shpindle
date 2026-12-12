// Purpose: DEBUG-only test data seeder for UI tests.
// Creates fixture BookRecord entries via the persistence layer.
//
// Key decisions:
// - Guarded by #if DEBUG — no effect in release builds.
// - Uses PersistenceActor.insertBook() for proper SwiftData integration.
// - Fixture fingerprints use deterministic SHA-256 hashes (not real file hashes).
// - File URLs use placeholder paths since readers are placeholders anyway.
// - Covers all 4 formats plus edge cases (long title, nil author, CJK).
//
// @coordinates-with: ShpindleApp.swift, PersistenceActor.swift, BookRecord.swift

#if DEBUG

import Foundation
import SwiftData

/// Creates fixture book entries for UI testing.
enum TestSeeder {


    /// Seeds the database with fixture books for UI test scenarios.
    ///
    /// - Parameter persistence: The persistence actor to insert books into.
    static func seedBooks(persistence: PersistenceActor) async {
        for fixture in Self.fixtures {
            do {
                _ = try await persistence.insertBook(fixture)
            } catch {
                AppLogger.general.warning("failed to seed '\(fixture.title)': \(error)")
            }
        }
    }

    /// Seeds the bundled `mini-epub3.epub` fixture as a real, openable EPUB.
    /// Copies the DebugFixtures bundle resource into `ImportedBooks/` and
    /// inserts a matching `BookRecord` so the book opens into the EPUB
    /// reader.
    ///
    /// Bug #214 / GH #834: the `.books` seed's EPUB fixtures are
    /// metadata-only (`makeRecord` writes no backing file), so tapping
    /// them never opens the EPUB reader — the same Bug #209 Cause-A defect
    /// that motivated `seedTwoBooks`. This seeds
    /// a single openable EPUB so the EPUB reader bottom-chrome verification
    /// test can exercise the real reader screen. The reader resolves the
    /// file by `fingerprintKey` (see `ReaderContainerView.resolvedFileURL`),
    /// so the faked SHA-256 hash is harmless — the path is derived from the
    /// canonical key, not re-hashed.
    static func seedMiniEPUB(persistence: PersistenceActor) async {
        await clearAllBooks(persistence: persistence)
        await insertMiniEPUB(persistence: persistence)
    }

    private static func insertMiniEPUB(persistence: PersistenceActor) async {

        let arguments = ProcessInfo.processInfo.arguments
        let fixture: (resourceName: String, title: String)
        if arguments.contains("--image-viewer-fixture") {
            fixture = ("image-viewer", "Image Viewer Fixture")
        } else if arguments.contains("--link-history-fixture") {
            fixture = ("link-history", "Link History Fixture")
        } else {
            fixture = ("mini-epub3", "Mini EPUB Fixture")
        }
        let resourceName = fixture.resourceName
        guard let bundleURL = Bundle.main.url(
            forResource: resourceName,
            withExtension: "epub",
            subdirectory: "DebugFixtures"
        ) else {
            AppLogger.general.warning("\(resourceName).epub not found in DebugFixtures bundle")
            return
        }

        guard let data = try? Data(contentsOf: bundleURL) else {
            AppLogger.general.warning("failed to read \(resourceName).epub from bundle")
            return
        }

        let hash = "00000000000000000000000000000000000000000000000000000000e9b00001"
        let fingerprint = DocumentFingerprint(
            contentSHA256: hash,
            fileByteCount: Int64(data.count),
            format: .epub
        )

        let booksDir = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ImportedBooks", isDirectory: true)
        try? FileManager.default.createDirectory(at: booksDir, withIntermediateDirectories: true)

        let safeName = fingerprint.canonicalKey.replacingOccurrences(of: ":", with: "_")
        let filePath = booksDir.appendingPathComponent(safeName).appendingPathExtension("epub")
        try? data.write(to: filePath)

        let provenance = ImportProvenance(
            source: .localCopy,
            importedAt: Date(),
            originalURLBookmarkData: nil
        )
        let record = BookRecord(
            fingerprintKey: fingerprint.canonicalKey,
            title: fixture.title,
            author: "Shpindle Tests",
            coverImagePath: nil,
            fingerprint: fingerprint,
            provenance: provenance,
            addedAt: Date()
        )

        do {
            _ = try await persistence.insertBook(record)
            // Task 0159: a highlight on the last footnote page, for a list jump.
            if arguments.contains("--jump-history-highlight") {
                let quote = "History Note 3"
                _ = try await persistence.addHighlight(
                    locator: Locator(
                        bookFingerprint: fingerprint, href: "page3.xhtml", progression: 0,
                        totalProgression: nil, cfi: nil, page: nil,
                        charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
                        textQuote: quote, textContextBefore: nil, textContextAfter: nil),
                    anchor: nil, selectedText: quote, color: "yellow", note: nil,
                    toBookWithKey: fingerprint.canonicalKey)
            }
        } catch {
            AppLogger.general.warning("failed to seed \(resourceName): \(error)")
        }
    }

    /// Seeds the bundled `multi-chapter-epub.epub` fixture (4 viewport-tall
    /// chapters) as a real, openable EPUB. Bug #1561 / Feature #85: the launch-arg
    /// analogue of the DebugBridge `multi-chapter-epub` seed, so an XCUITest can
    /// drive a REAL cross-chapter scroll in the legacy #71 continuous-stitch path
    /// (the DebugBridge openurl seed is flaky on this host). Mirrors `seedMiniEPUB`;
    /// the reader resolves the file by `fingerprintKey`, so the synthetic SHA is
    /// harmless.
    static func seedMultiChapterEPUB(persistence: PersistenceActor) async {
        await clearAllBooks(persistence: persistence)
        await insertMultiChapterEPUB(persistence: persistence)
    }

    private static func insertMultiChapterEPUB(persistence: PersistenceActor) async {
        // Task 0047: one chapter long enough that a small page-height change moves page breaks.
        let longChapter = ProcessInfo.processInfo.arguments.contains("--long-chapter-fixture")
        guard let bundleURL = Bundle.main.url(
            forResource: longChapter ? "long-chapter" : "multi-chapter-epub",
            withExtension: "epub",
            subdirectory: "DebugFixtures"
        ) else {
            AppLogger.general.warning("multi-chapter-epub.epub not found in DebugFixtures bundle")
            return
        }

        guard let data = try? Data(contentsOf: bundleURL) else {
            AppLogger.general.warning("failed to read multi-chapter-epub.epub from bundle")
            return
        }

        let hash = "00000000000000000000000000000000000000000000000000000000e9bcc001"
        let fingerprint = DocumentFingerprint(
            contentSHA256: hash,
            fileByteCount: Int64(data.count),
            format: .epub
        )

        let booksDir = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ImportedBooks", isDirectory: true)
        try? FileManager.default.createDirectory(at: booksDir, withIntermediateDirectories: true)

        let safeName = fingerprint.canonicalKey.replacingOccurrences(of: ":", with: "_")
        let filePath = booksDir.appendingPathComponent(safeName).appendingPathExtension("epub")
        try? data.write(to: filePath)

        let provenance = ImportProvenance(
            source: .localCopy,
            importedAt: Date(),
            originalURLBookmarkData: nil
        )
        let record = BookRecord(
            fingerprintKey: fingerprint.canonicalKey,
            title: "Multi-Chapter EPUB Fixture",
            author: "Shpindle Tests",
            coverImagePath: nil,
            fingerprint: fingerprint,
            provenance: provenance,
            addedAt: Date()
        )

        do {
            _ = try await persistence.insertBook(record)
        } catch {
            AppLogger.general.warning("failed to seed multi-chapter-epub: \(error)")
        }
    }

    /// Seeds two real, openable EPUBs for Feature #37's per-book-settings
    /// isolation test, which needs two distinct books (Bug #209 / GH #804).
    static func seedTwoBooks(persistence: PersistenceActor) async {
        await clearAllBooks(persistence: persistence)
        clearPerBookSettings()
        await insertMiniEPUB(persistence: persistence)
        await insertMultiChapterEPUB(persistence: persistence)
    }

    /// Removes the file-backed per-book settings overrides. Bug #209 /
    /// GH #804 (Codex audit): `clearKnownPreferences` wipes only
    /// UserDefaults, but per-book overrides are JSON files under
    /// `Application Support/PerBookSettings` (see
    /// `ReaderContainerView.perBookSettingsBaseURL`). Feature #37's
    /// isolation / persistence tests reopen books with fixed fingerprint
    /// keys, so a leftover override from a prior run would make the
    /// "toggle starts OFF" assertions nondeterministic. `seedTwoBooks`
    /// clears the directory so every run starts from a known-empty state.
    private static func clearPerBookSettings() {
        let dir = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PerBookSettings", isDirectory: true)
        guard FileManager.default.fileExists(atPath: dir.path) else { return }
        do {
            try FileManager.default.removeItem(at: dir)
        } catch {
            AppLogger.general.warning("failed to clear PerBookSettings: \(error)")
        }
    }

    /// Deletes all books from the database for a clean test state.
    ///
    /// - Parameter persistence: The persistence actor to clear.
    static func clearAllBooks(persistence: PersistenceActor) async {
        do {
            let books = try await persistence.fetchAllLibraryBooks()
            for book in books {
                try await persistence.deleteBook(fingerprintKey: book.fingerprintKey)
            }
        } catch {
            AppLogger.general.warning("failed to clear books: \(error)")
        }
    }

    /// UserDefaults keys that production code persists app-state to.
    /// Bug #152 (GH #426): `--uitesting` swaps the SwiftData store for
    /// in-memory but UserDefaults survives across `XCUIApplication.launch()`
    /// cycles, so empty-state UI assertions flake based on residual
    /// state from prior simulator sessions. The `--reset-preferences`
    /// launch arg invokes `clearKnownPreferences(in:)` to wipe this list.
    ///
    /// Keep this list aligned with where each subsystem persists. New
    /// UserDefaults keys added to production code should be reflected
    /// here so empty-state tests stay deterministic.
    static let knownPreferenceKeys: [String] = [
        // Library
        OpenBookRestore.defaultsKey,
        "library.sortOrder",
        "library.viewMode",
        // Reader (settings + tap zones)
        "readerTheme",
        "readerEPUBTextBrightnessOffset",
        "readerHapticOnPageTurn",
        "readerTypography",
        "readerUseCustomBackground",
        "readerBackgroundOpacity",
        "readerEPUBLayout",
        "readerChineseConversion",
        "readerTapZoneConfig",
        "readerShowTimeLeft",
        // Task 0134: Settings › Reading › Brightness gesture
        "readerBrightnessGestureEnabled",
        "readerSpeed.global",
        // Task 0111: Settings › Sync settings
        "shpindex.syncSettings",
    ]

    /// Removes every key in `knownPreferenceKeys` from the supplied
    /// `UserDefaults`. Idempotent — keys that don't exist are skipped.
    /// Bug #152 / GH #426 fix.
    ///
    /// - Parameter defaults: The store to wipe. Defaults to
    ///   `UserDefaults.standard` so production callers don't need to
    ///   know which store the app reads from. Tests can pass a
    ///   purpose-built `UserDefaults(suiteName:)` to avoid touching
    ///   the host's real preferences.
    static func clearKnownPreferences(in defaults: UserDefaults = .standard) {
        for key in knownPreferenceKeys {
            defaults.removeObject(forKey: key)
        }
        // Task 0159: saved Back/Forward history, so a fresh start has none.
        ReaderJumpHistoryStore.shared.removeAllForTesting()
        // Task 0120: per-book reading speeds, so a fresh start really estimates.
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix(ReadingSpeedStore.bookKeyPrefix) {
            defaults.removeObject(forKey: key)
        }
    }

    // MARK: - Fixture Data

    /// All fixture book records for seeding.
    ///
    /// SHA-256 suffixes use only valid hex chars (0-9, a-f) to pass
    /// DocumentFingerprint validation.
    /// Fixed dates ensure deterministic ordering across test runs.
    static let fixtures: [BookRecord] = {
        // Base date: 2024-03-01 00:00:00 UTC (700_000_000 seconds since reference date)
        let baseDate = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let increment: TimeInterval = 3600 // 1 hour between fixtures

        return [
            // Standard format fixtures
            makeRecord(
                format: .epub,
                sha256Suffix: "e00b0001",
                title: "Test EPUB Book",
                author: "Test Author",
                byteCount: 102_400,
                date: baseDate
            ),
            makeRecord(
                format: .pdf,
                sha256Suffix: "0df00001",
                title: "Test PDF Document",
                author: "PDF Author",
                byteCount: 204_800,
                date: baseDate.addingTimeInterval(increment)
            ),
            makeRecord(
                format: .txt,
                sha256Suffix: "00a00001",
                title: "Test Plain Text",
                author: nil,
                byteCount: 1_024,
                date: baseDate.addingTimeInterval(increment * 2)
            ),
            makeRecord(
                format: .md,
                sha256Suffix: "0d000001",
                title: "Test Markdown",
                author: "MD Author",
                byteCount: 2_048,
                date: baseDate.addingTimeInterval(increment * 3)
            ),

            // Edge case: long title
            makeRecord(
                format: .txt,
                sha256Suffix: "10face01",
                title: "A Very Long Book Title That Should Definitely Trigger Truncation in Both Grid and List Modes",
                author: "Author Name",
                byteCount: 512,
                date: baseDate.addingTimeInterval(increment * 4)
            ),

            // Edge case: CJK title
            makeRecord(
                format: .txt,
                sha256Suffix: "c0a00001",
                title: "中文日本語한국어",
                author: nil,
                byteCount: 768,
                date: baseDate.addingTimeInterval(increment * 5)
            ),

            // Edge case: unread book
            makeRecord(
                format: .epub,
                sha256Suffix: "00dead01",
                title: "Unread Book",
                author: "Author",
                byteCount: 51_200,
                date: baseDate.addingTimeInterval(increment * 6)
            ),

            // Edge case: password-protected PDF placeholder
            makeRecord(
                format: .pdf,
                sha256Suffix: "0bead001",
                title: "Protected PDF",
                author: nil,
                byteCount: 307_200,
                date: baseDate.addingTimeInterval(increment * 7)
            ),
        ]
    }()

    // MARK: - Private Helpers

    /// Creates a deterministic BookRecord for testing.
    ///
    /// SHA-256 is faked: 56 zeros + the suffix, padded to 64 hex chars.
    /// This is not a real hash but satisfies DocumentFingerprint validation.
    private static func makeRecord(
        format: BookFormat,
        sha256Suffix: String,
        title: String,
        author: String?,
        byteCount: Int64,
        date: Date
    ) -> BookRecord {
        // Pad suffix to create a valid 64-char lowercase hex string
        let paddedHash = String(repeating: "0", count: max(0, 64 - sha256Suffix.count))
            + sha256Suffix.lowercased()
        let hash = String(paddedHash.suffix(64))

        // DocumentFingerprint.validated returns nil if hash is invalid
        // For test fixtures, we construct directly since we control the hash format
        let fingerprint = DocumentFingerprint(
            contentSHA256: hash,
            fileByteCount: byteCount,
            format: format
        )

        let provenance = ImportProvenance(
            source: .localCopy,
            importedAt: date,
            originalURLBookmarkData: nil
        )

        return BookRecord(
            fingerprintKey: fingerprint.canonicalKey,
            title: title,
            author: author,
            coverImagePath: nil,
            fingerprint: fingerprint,
            provenance: provenance,
            addedAt: date
        )
    }
}

#endif
