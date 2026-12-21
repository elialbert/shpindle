// Purpose: DEBUG-only seeding for the reader render regression harness
// (task 0051). Loads `reader-render.epub` into a clean library with highlights,
// ink and a saved reading position at known places.
//
// Key decisions:
// - `--render-position=<name>` picks where the saved position lands. The ink is
//   anchored at the `ink` progression, so restore and ink resolve to the same
//   page whatever the page count is.
//   `chapterEnd` and `appendix` sit either side of the chapter edge (task 0178).
// - `--render-font-size=<n>` overrides the default font size (task 0060).
// - The position is saved as a Readium envelope, the form the reader itself
//   writes, so reopening goes through the real restore path.
// - Fixed ink ids: deleting a book keeps its ink, so reseeding must upsert.
// - Task 0126: `--render-book=uneven|rtl` seeds a read-aloud fixture instead
//   (no highlights or ink): `reader-render-inline.epub` (task 0135: inline markup
//   for teammate quotes), `reader-render-uneven.epub` (a page-tall plate after
//   each of the first 30 lines) or `reader-render-rtl.epub` (Hebrew, rtl).
// - Task 0166: `--render-book=repeat` (`reader-render-repeat.epub`): one sentence
//   twice, highlighted by you both times and shared by a teammate only the second
//   time, plus a 3-character overlap between yours and a teammate's.
// - Task 0224: `--render-book=ornament` (`reader-render-ornament.epub`, built by
//   scripts/make-ornament-fixture.py): a section-break image, the same bar as a CSS
//   background, and a large plate on the first page (`--render-position=ornament`).
//
// @coordinates-with: ShpindleApp.swift, ReaderRenderRecorder.swift,
//   ShpindleUITests/Reader/ReaderRenderTestCase.swift

#if DEBUG

import Foundation
import ReadiumShared
import UIKit

extension TestSeeder {

    private static let renderHref = "OEBPS/chapter1.xhtml"
    /// Paragraphs in the fixture's long chapter.
    private static let renderParagraphs = 240
    /// Highlighted paragraphs: wide enough to cover the `highlight` page.
    private static let renderHighlighted = 124...142

    private static let renderPositions: [String: Double] = [
        "ink": 0.30, "highlight": 0.55, "link": 0.70, "plain": 0.85,
        // Task 0152: the chapter's opening page, which holds the tide chart.
        "image": 0.0,
        // Task 0126 read-aloud books (layout progressions).
        "uneven": 0.85, "rtl": 0.50, "inline": 0.0, "repeat": 0.0,
        // Task 0224: the ornament book's first page (an ornament, a CSS-background break, a plate).
        "ornament": 0.0,
        // Task 0178: either side of the chapter edge (see `renderPositionHrefs`).
        "chapterEnd": 0.999, "appendix": 0.0,
    ]

    /// Positions outside the long chapter (task 0178).
    private static let renderPositionHrefs = ["appendix": "OEBPS/appendix.xhtml"]

    /// A book the render harness can seed.
    private struct RenderBook {
        let resource: String
        let title: String
        /// Fake content hash: each book its own fingerprint.
        let sha: String
        let decorated: Bool
    }

    private static var renderBookName: String? {
        ProcessInfo.processInfo.arguments
            .first { $0.hasPrefix("--render-book=") }?
            .split(separator: "=").last.map(String.init)
    }

    private static var renderBook: RenderBook {
        switch renderBookName {
        case "repeat":
            return RenderBook(
                resource: "reader-render-repeat", title: "Reader Render Repeat",
                sha: "00000000000000000000000000000000000000000000000000000000e9b01264", decorated: false)
        case "uneven":
            return RenderBook(
                resource: "reader-render-uneven", title: "Reader Render Uneven",
                sha: "00000000000000000000000000000000000000000000000000000000e9b01261", decorated: false)
        case "inline":
            return RenderBook(
                resource: "reader-render-inline", title: "Reader Render Inline",
                sha: "00000000000000000000000000000000000000000000000000000000e9b01263", decorated: false)
        case "ornament":
            return RenderBook(
                resource: "reader-render-ornament", title: "Reader Render Ornament",
                sha: "00000000000000000000000000000000000000000000000000000000e9b01265", decorated: false)
        case "rtl":
            return RenderBook(
                resource: "reader-render-rtl", title: "Reader Render RTL",
                sha: "00000000000000000000000000000000000000000000000000000000e9b01262", decorated: false)
        default:
            return RenderBook(
                resource: "reader-render", title: "Reader Render Fixture",
                sha: "00000000000000000000000000000000000000000000000000000000e9b00051", decorated: true)
        }
    }

    /// Task 0135: teammate quotes for the `inline` book, worded as the server
    /// reports them (plain text, no soft hyphen, line break as a space). Each
    /// spans inline elements in `reader-render-inline.epub`.
    static var renderTeammateQuotes: [RenderTeammateQuote] {
        if renderBookName == "repeat" { return repeatTeammateQuotes }
        var quotes: [RenderTeammateQuote] = [
            .init(id: "inline-1", quote: "The lighthouse keeper counts the tidemarks each evening"),
            .init(id: "inline-2", quote: "checks the rope and the lantern before dusk"),
        ]
        // Task 0245: with a place in the chapter, the quotes are paragraphs of the default book's
        // long chapter (about its second page), so the navigator can find them.
        if renderTeammateProgression != nil {
            quotes = [
                .init(id: "inline-1", quote: "Para 020. The keeper counts tide 020 and writes it down."),
                .init(id: "inline-2", quote: "Para 021. The keeper counts tide 021 and writes it down."),
            ]
        }
        // Task 0229: the heading is the first line of the page.
        if ProcessInfo.processInfo.arguments.contains("--render-teammate-first-line") {
            quotes.append(.init(id: "inline-3", quote: "Inline Markup"))
        }
        // Task 0229: two separate words on the page's first line (the heading).
        if ProcessInfo.processInfo.arguments.contains("--render-teammate-same-line") {
            quotes.append(.init(id: "inline-4", quote: "Inline"))
            quotes.append(.init(id: "inline-5", quote: "Markup"))
        }
        return quotes
    }

    /// Task 0245: `--render-teammate-progression=<0..1>` gives the harness quotes a place in the
    /// chapter, so a link can aim at a page of the chapter other than the one the book is saved on.
    static var renderTeammateProgression: Double? {
        ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--render-teammate-progression=") }
            .flatMap { Double($0.dropFirst("--render-teammate-progression=".count)) }
    }

    struct RenderTeammateQuote {
        let id: String
        let quote: String
        var before: String?
        var after: String?
        var note: String?
    }

    /// Task 0166: the `repeat` book's sentence, said twice.
    static let repeatSentence = "The keeper rings the bell at noon."

    /// Task 0166: the teammate shares the second copy only, and overlaps your
    /// "low and the dog" by "low".
    private static let repeatTeammateQuotes: [RenderTeammateQuote] = [
        .init(id: "repeat-shared", quote: repeatSentence, before: "Second time. ", after: " Then supper.",
              note: "Teammate note on the second bell"),
        .init(id: "repeat-short", quote: "The tide was low", before: "Short overlap. ", after: " and the dog",
              note: "Teammate note on the tide"),
    ]

    /// Task 0166: yours on both copies of the sentence and across the short overlap.
    private static func seedRenderRepeat(
        persistence: PersistenceActor, fingerprint: DocumentFingerprint
    ) async throws {
        let rows: [(quote: String, before: String, after: String, note: String)] = [
            (repeatSentence, "First time. ", " Then lunch.", "My note on the first bell"),
            (repeatSentence, "Second time. ", " Then supper.", "My note on the second bell"),
            ("low and the dog", "Short overlap. The tide was ", " sat still.", "My note on the dog"),
        ]
        for row in rows {
            let locator = Locator(
                bookFingerprint: fingerprint, href: renderHref,
                progression: nil, totalProgression: nil, cfi: nil, page: nil,
                charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
                textQuote: row.quote, textContextBefore: row.before, textContextAfter: row.after)
            _ = try await persistence.addHighlight(
                locator: locator, anchor: nil, selectedText: row.quote,
                color: NamedHighlightColor.yellow.rawValue, note: row.note,
                toBookWithKey: fingerprint.canonicalKey)
        }
    }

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

        let book = renderBook
        guard let url = Bundle.main.url(
            forResource: book.resource, withExtension: "epub", subdirectory: "DebugFixtures"
        ), let data = try? Data(contentsOf: url) else {
            AppLogger.general.warning("\(book.resource).epub not found in DebugFixtures bundle")
            return
        }
        let fingerprint = DocumentFingerprint(
            contentSHA256: book.sha,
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
                title: book.title,
                author: "Shpindle Tests",
                coverImagePath: nil,
                fingerprint: fingerprint,
                provenance: ImportProvenance(
                    source: .localCopy, importedAt: Date(), originalURLBookmarkData: nil
                ),
                addedAt: Date()
            ))
            if book.decorated {
                try await seedRenderHighlights(persistence: persistence, fingerprint: fingerprint)
                try await seedRenderInk(persistence: persistence, fingerprint: fingerprint)
            }
            if renderBookName == "repeat" {
                try await seedRenderRepeat(persistence: persistence, fingerprint: fingerprint)
            }
            if ProcessInfo.processInfo.arguments.contains("--render-teammate-cover") {
                try await seedRenderCover(persistence: persistence, fingerprint: fingerprint)
            }
            try await seedRenderPosition(persistence: persistence, fingerprint: fingerprint)
            if ProcessInfo.processInfo.arguments.contains("--tts-test-mode") {
                // Task 0158: a cover, so read-aloud's now-playing info carries art.
                let size = CGSize(width: 120, height: 180)
                let cover = UIGraphicsImageRenderer(size: size).image { ctx in
                    UIColor.systemTeal.setFill()
                    ctx.fill(CGRect(origin: .zero, size: size))
                }
                try CustomCoverStore.saveCover(cover, for: key)
                // A known starting speed, whatever an earlier run persisted.
                TTSPreferences().rate = 0.5
            }
            if ProcessInfo.processInfo.environment["SHPINDLE_PERF_LOG"] != nil {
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
                color: NamedHighlightColor.allCases[index % NamedHighlightColor.allCases.count].rawValue, note: nil, toBookWithKey: fingerprint.canonicalKey
            )
        }
    }

    /// Task 0164: your own highlight on exactly the first teammate quote, so the
    /// teammate's highlight is fully covered by yours.
    private static func seedRenderCover(
        persistence: PersistenceActor, fingerprint: DocumentFingerprint
    ) async throws {
        guard let quote = renderTeammateQuotes.first?.quote else { return }
        let locator = Locator(
            bookFingerprint: fingerprint, href: renderHref,
            progression: nil, totalProgression: nil, cfi: nil, page: nil,
            charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: quote, textContextBefore: nil, textContextAfter: nil)
        _ = try await persistence.addHighlight(
            locator: locator, anchor: nil, selectedText: quote,
            color: NamedHighlightColor.yellow.rawValue, note: "My note on the shared line",
            toBookWithKey: fingerprint.canonicalKey)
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
            persistence: persistence, fingerprint: fingerprint,
            href: renderPositionHrefs[String(name)] ?? renderHref, progression: progression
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
        guard let envelope = ReadiumEPUBReaderViewModel.makeShpindleLocator(
            from: readium,
            fingerprintKey: fingerprint.canonicalKey,
            fingerprint: fingerprint,
            originalFormat: .epub
        ), let legacy = envelope.legacyLocator else { return }
        try await persistence.saveShpindleLocator(
            bookFingerprintKey: fingerprint.canonicalKey,
            shpindleLocator: envelope,
            legacyLocator: legacy,
            deviceId: "reader-render-fixture"
        )
    }
}

#endif
