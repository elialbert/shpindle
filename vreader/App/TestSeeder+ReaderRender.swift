// Purpose: DEBUG-only seeding for the reader render regression harness
// (task 0051). Loads `reader-render.epub` into a clean library with highlights,
// ink and a saved reading position at known places.
//
// Key decisions:
// - `--render-position=<name>` picks where the saved position lands. The ink is
//   anchored at the `ink` progression, so restore and ink resolve to the same
//   page whatever the page count is.
// - `--render-font-size=<n>` overrides the default font size (task 0060).
// - The position is saved as a Readium envelope, the form the reader itself
//   writes, so reopening goes through the real restore path.
// - Fixed ink ids: deleting a book keeps its ink, so reseeding must upsert.
//
// @coordinates-with: VReaderApp.swift, ReaderRenderRecorder.swift,
//   vreaderUITests/Reader/ReaderRenderTestCase.swift

#if DEBUG

import Foundation
import ReadiumShared

extension TestSeeder {

    private static let renderHref = "OEBPS/chapter1.xhtml"
    /// Paragraphs in the fixture's long chapter.
    private static let renderParagraphs = 240
    /// Highlighted paragraphs: wide enough to cover the `highlight` page.
    private static let renderHighlighted = 124...142

    private static let renderPositions: [String: Double] = [
        "ink": 0.30, "highlight": 0.55, "link": 0.70, "plain": 0.85,
    ]

    static func seedReaderRender(persistence: PersistenceActor) async {
        await clearAllBooks(persistence: persistence)
        clearKnownPreferences()
        OpenSnapshotStore.shared.removeAll()
        // A fresh library has no line fit from last time either.
        for key in UserDefaults.standard.dictionaryRepresentation().keys
        where key.hasPrefix(ReadiumReaderCoordinator.lineFitKey(nil)) {
            UserDefaults.standard.removeObject(forKey: key)
        }
        seedRenderPreferences()

        guard let url = Bundle.main.url(
            forResource: "reader-render", withExtension: "epub", subdirectory: "DebugFixtures"
        ), let data = try? Data(contentsOf: url) else {
            AppLogger.general.warning("reader-render.epub not found in DebugFixtures bundle")
            return
        }
        let fingerprint = DocumentFingerprint(
            contentSHA256: "00000000000000000000000000000000000000000000000000000000e9b00051",
            fileByteCount: Int64(data.count),
            format: .epub
        )
        let key = fingerprint.canonicalKey
        do {
            let booksDir = FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("ImportedBooks", isDirectory: true)
            try FileManager.default.createDirectory(at: booksDir, withIntermediateDirectories: true)
            try data.write(to: booksDir
                .appendingPathComponent(key.replacingOccurrences(of: ":", with: "_"))
                .appendingPathExtension("epub"))
            _ = try await persistence.insertBook(BookRecord(
                fingerprintKey: key,
                title: "Reader Render Fixture",
                author: "VReader Tests",
                coverImagePath: nil,
                fingerprint: fingerprint,
                provenance: ImportProvenance(
                    source: .localCopy, importedAt: Date(), originalURLBookmarkData: nil
                ),
                addedAt: Date()
            ))
            try await seedRenderHighlights(persistence: persistence, fingerprint: fingerprint)
            try await seedRenderInk(persistence: persistence, fingerprint: fingerprint)
            try await seedRenderPosition(persistence: persistence, fingerprint: fingerprint)
            if ProcessInfo.processInfo.environment["VREADER_PERF_LOG"] != nil {
                try await seedPerformanceBookmark(persistence: persistence, fingerprint: fingerprint, href: renderHref)
            }
        } catch {
            AppLogger.general.warning("failed to seed reader-render: \(error)")
        }
    }

    /// Written to the app domain (not passed as a launch argument) so a test
    /// can still change the font size in the Display panel. Keys are spelled out
    /// because `ReaderSettingsStore` is main-actor bound and seeding runs while
    /// the main thread waits.
    private static func seedRenderPreferences() {
        let defaults = UserDefaults.standard
        defaults.set(EPUBLayoutPreference.paged.rawValue, forKey: "readerEPUBLayout")
        let requested = ProcessInfo.processInfo.arguments
            .first { $0.hasPrefix("--render-font-size=") }?
            .split(separator: "=").last.flatMap { Double($0) }
        let fontSize = requested.map { CGFloat($0) } ?? TypographySettings.defaultFontSize
        let typography = TypographySettings(fontSize: fontSize, lineSpacing: 1.5)
        if let data = try? JSONEncoder().encode(typography) {
            defaults.set(data, forKey: "readerTypography")
        }
    }

    /// Task 0127: a `--uitesting-no-seed` relaunch with `--render-font-size=<n>`
    /// keeps the library and its saved position but lays the book out anew, as
    /// a settings change or a new build can between two sessions.
    static func applyRenderFontSizeOverride() {
        guard let requested = ProcessInfo.processInfo.arguments
            .first(where: { $0.hasPrefix("--render-font-size=") })?
            .split(separator: "=").last.flatMap({ Double($0) }) else { return }
        let defaults = UserDefaults.standard
        var typography = defaults.data(forKey: "readerTypography")
            .flatMap { try? JSONDecoder().decode(TypographySettings.self, from: $0) }
            ?? TypographySettings(fontSize: TypographySettings.defaultFontSize, lineSpacing: 1.5)
        typography.fontSize = CGFloat(requested)
        if let data = try? JSONEncoder().encode(typography) {
            defaults.set(data, forKey: "readerTypography")
        }
    }

    private static func seedRenderHighlights(
        persistence: PersistenceActor, fingerprint: DocumentFingerprint
    ) async throws {
        for index in renderHighlighted {
            let number = String(format: "%03d", index)
            let quote = "The keeper counts tide \(number)"
            let locator = Locator(
                bookFingerprint: fingerprint,
                href: renderHref,
                progression: Double(index) / Double(renderParagraphs),
                totalProgression: nil,
                cfi: nil, page: nil,
                charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
                textQuote: quote,
                textContextBefore: "Para \(number). ",
                textContextAfter: " and writes it down."
            )
            _ = try await persistence.addHighlight(
                locator: locator, anchor: nil, selectedText: quote,
                color: "yellow", note: nil, toBookWithKey: fingerprint.canonicalKey
            )
        }
    }

    private static func seedRenderInk(
        persistence: PersistenceActor, fingerprint: DocumentFingerprint
    ) async throws {
        guard let id = UUID(uuidString: "00000000-0000-4000-8000-000000000051"),
              let progression = renderPositions["ink"] else { return }
        // A thick band across the middle of the page, easy to gesture over.
        let strokes = try [4400, 5000, 5600].map { y in
            try InkStroke(flatCoordinates: [1500, y, 5000, y + 100, 8500, y])
        }
        let record = try InkAnnotationRecord(
            id: id,
            bookId: fingerprint.canonicalKey,
            bookFingerprintKey: fingerprint.canonicalKey,
            fileSha256: fingerprint.contentSHA256,
            locator: InkAnchorBuilder.makeAnchor(href: renderHref, progression: progression),
            color: "#FF3B30",
            opacity: InkConstants.defaultOpacity,
            width: InkConstants.defaultNormalizedWidth,
            strokes: strokes,
            layout: InkLayout(aspectRatio: 0.5, fontSize: Double(TypographySettings.defaultFontSize), layoutId: InkConstants.readiumLayoutId),
            clientData: nil,
            rev: 0,
            deleted: false,
            clientCreatedAt: Date(),
            createdAt: Date(),
            updatedAt: Date()
        )
        _ = try await persistence.saveLocalInkUpsert(record)
    }

    private static func seedRenderPosition(
        persistence: PersistenceActor, fingerprint: DocumentFingerprint
    ) async throws {
        let argument = ProcessInfo.processInfo.arguments
            .first { $0.hasPrefix("--render-position=") }
        guard let name = argument?.split(separator: "=").last,
              let progression = renderPositions[String(name)] else { return }
        try await seedReadiumPosition(
            persistence: persistence, fingerprint: fingerprint, href: renderHref, progression: progression
        )
    }

    static func seedReadiumPosition(
        persistence: PersistenceActor, fingerprint: DocumentFingerprint, href: String, progression: Double
    ) async throws {
        guard let href = AnyURL(string: href) else { return }
        let readium = ReadiumShared.Locator(
            href: href,
            mediaType: .xhtml,
            locations: .init(progression: progression)
        )
        guard let envelope = ReadiumEPUBReaderViewModel.makeVReaderLocator(
            from: readium,
            fingerprintKey: fingerprint.canonicalKey,
            fingerprint: fingerprint,
            originalFormat: .epub
        ), let legacy = envelope.legacyLocator else { return }
        try await persistence.saveVReaderLocator(
            bookFingerprintKey: fingerprint.canonicalKey,
            vreaderLocator: envelope,
            legacyLocator: legacy,
            deviceId: "reader-render-fixture"
        )
    }
}

#endif
