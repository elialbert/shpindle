// Frozen persisted types for SchemaV11. Preserve their store shape.

import Foundation
import SwiftData

extension SchemaV11 {
    @Model
    final class Book {
        // MARK: - Identity

        /// Primitive unique key derived from DocumentFingerprint.canonicalKey.
        /// Format: "{format}:{contentSHA256}:{fileByteCount}"
        @Attribute(.unique) var fingerprintKey: String

        /// Full fingerprint for domain logic. Must not be mutated after initialization
        /// except via `updateFingerprint(_:)`. SwiftData @Model `didSet` observers are
        /// unreliable, so derived field sync is done explicitly in `updateFingerprint(_:)`.
        private(set) var fingerprint: DocumentFingerprint

        // MARK: - Metadata

        var title: String
        var author: String?

        /// Relative path to cover image in app sandbox. Nil if no cover.
        var coverImagePath: String?

        /// BookFormat.rawValue — derived from fingerprint, stored for query indexing.
        private(set) var format: String

        /// Derived from fingerprint — stored for query indexing.
        private(set) var fileByteCount: Int64

        /// IANA encoding name detected at import (TXT only). Nil for non-text formats.
        /// Stored for consistent reopen without re-detection.
        var detectedEncoding: String?

        /// Original file extension at import time (e.g. "mobi", "prc", "azw" for AZW3-canonical books).
        /// Nil for legacy rows imported before SchemaV5. New imports always populate this from the source URL.
        var originalExtension: String?

        /// Cross-platform CANONICAL identity for converted-Kindle books (SchemaV10,
        /// feature #108): `azw3:{sha256_of_source}:{source_byte_count}` — the SHA-256
        /// of the ORIGINAL `.azw3`/`.mobi`/`.prc` bytes (per
        /// `contracts/identity/DECISION.md`). The converted-EPUB `fingerprintKey` is
        /// the platform-local primary key (drives rendering + the blob-identity
        /// invariant); this is the platform-neutral identity for cross-device/Android
        /// dedup. Nil for native (non-converted) imports AND for books imported before
        /// #108 (their source bytes were discarded → un-re-keyable, grandfathered).
        var sourceCanonicalKey: String?

        // MARK: - File State (SchemaV6, feature #47)

        /// Raw value of BookFileState. Defaults to "local" so existing rows upgraded
        /// from SchemaV5 light up as locally-present without a backfill.
        /// Use `BookFileState(rawValue:)` to typecheck at the API surface.
        var fileState: String = BookFileState.local.rawValue

        /// Unused: path of the file on the removed backup server. Kept until the
        /// schema cleanup (task 0034).
        var blobPath: String?

        // MARK: - Import Provenance

        var provenance: ImportProvenance

        // MARK: - Library State

        var addedAt: Date
        var lastOpenedAt: Date?
        var isFavorite: Bool
        var tags: [String]

        // MARK: - Series

        /// Series name for grouping books. Nil if not part of a series.
        var seriesName: String?

        /// Position within the series (1-based). Nil if not part of a series
        /// or position is unknown.
        var seriesIndex: Int?

        // MARK: - Indexing-Produced Metadata

        /// Total word count, populated by background indexer after import.
        var totalWordCount: Int?

        /// Total page count (meaningful for PDF; estimated for reflowable).
        var totalPageCount: Int?

        /// Total text length in UTF-16 code units (canonical for TXT offset calculations).
        var totalTextLengthUTF16: Int?

        // MARK: - Relationships

        @Relationship(deleteRule: .cascade) var readingPosition: ReadingPosition?
        @Relationship(deleteRule: .cascade) var bookmarks: [Bookmark]
        @Relationship(deleteRule: .cascade) var highlights: [Highlight]
        @Relationship(deleteRule: .cascade) var annotations: [AnnotationNote]

        /// Collections this book belongs to. Managed by BookCollection's inverse relationship.
        var bookCollections: [BookCollection]

        // MARK: - Init

        init(
            fingerprint: DocumentFingerprint,
            title: String,
            author: String? = nil,
            coverImagePath: String? = nil,
            provenance: ImportProvenance,
            addedAt: Date = Date(),
            isFavorite: Bool = false,
            tags: [String] = [],
            originalExtension: String? = nil,
            sourceCanonicalKey: String? = nil
        ) {
            self.fingerprintKey = fingerprint.canonicalKey
            self.fingerprint = fingerprint
            // Defense-in-depth: normalize title even though extractors should sanitize.
            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            self.title = trimmedTitle.isEmpty ? "Untitled" : String(trimmedTitle.prefix(255))
            self.author = author
            self.coverImagePath = coverImagePath
            self.format = fingerprint.format.rawValue
            self.fileByteCount = fingerprint.fileByteCount
            self.provenance = provenance
            self.addedAt = addedAt
            self.isFavorite = isFavorite
            self.tags = tags
            self.originalExtension = originalExtension
            self.sourceCanonicalKey = sourceCanonicalKey
            self.bookmarks = []
            self.highlights = []
            self.annotations = []
            self.bookCollections = []
        }

        // MARK: - Explicit Sync

        /// Updates the fingerprint and syncs all derived fields.
        /// Use this instead of setting `fingerprint` directly, because
        /// SwiftData @Model classes do not reliably fire `didSet` observers.
        func updateFingerprint(_ newFingerprint: DocumentFingerprint) {
            fingerprint = newFingerprint
            syncDerivedFields()
        }

        // MARK: - Private

        private func syncDerivedFields() {
            fingerprintKey = fingerprint.canonicalKey
            format = fingerprint.format.rawValue
            fileByteCount = fingerprint.fileByteCount
        }
    }

    @Model
    final class ReadingPosition {
        /// Locator-based canonical hash for sync key.
        private(set) var locatorHash: String

        /// Full locator for the current reading position.
        /// Mutate via `updateLocator(_:)` — SwiftData `didSet` is unreliable.
        private(set) var locator: Locator

        /// Raw JSON bytes of the engine-agnostic `ShpindleLocator` envelope (SchemaV8,
        /// Feature #42). Stored as a simple Data? column — like Highlight.anchorData —
        /// so legacy rows that predate the column read back as nil instead of
        /// crashing. Decode with `ShpindleLocator` for typed access. nil until a save
        /// populates it (lazy dual-write; the legacy `locator` is always written too).
        var vreaderLocatorData: Data?

        /// When the position was last updated.
        var updatedAt: Date

        /// Device that last updated this position.
        var deviceId: String

        // MARK: - Explicit Sync

        /// Updates the locator and syncs the derived locatorHash.
        /// Use this instead of setting `locator` directly, because
        /// SwiftData @Model classes do not reliably fire `didSet` observers.
        func updateLocator(_ newLocator: Locator) {
            locator = newLocator
            locatorHash = newLocator.canonicalHash
        }

        // MARK: - Relationship

        var book: Book?

        // MARK: - Init

        init(
            locator: Locator,
            updatedAt: Date = Date(),
            deviceId: String = ""
        ) {
            self.locatorHash = locator.canonicalHash
            self.locator = locator
            self.updatedAt = updatedAt
            self.deviceId = deviceId
        }
    }

    @Model
    final class Bookmark {
        @Attribute(.unique) var bookmarkId: UUID

        /// Primitive key for sync: "{bookFingerprintKey}:{locatorHash}"
        private(set) var profileKey: String

        /// Mutate via `updateLocator(_:)` — SwiftData `didSet` is unreliable.
        private(set) var locator: Locator
        var title: String?
        var createdAt: Date
        var updatedAt: Date

        /// Updates the locator and syncs the derived profileKey.
        /// Use this instead of setting `locator` directly, because
        /// SwiftData @Model classes do not reliably fire `didSet` observers.
        func updateLocator(_ newLocator: Locator) {
            locator = newLocator
            profileKey = "\(newLocator.bookFingerprint.canonicalKey):\(newLocator.canonicalHash)"
        }

        // MARK: - Relationship

        var book: Book?

        // MARK: - Init

        init(
            bookmarkId: UUID = UUID(),
            locator: Locator,
            title: String? = nil,
            createdAt: Date = Date()
        ) {
            self.bookmarkId = bookmarkId
            self.profileKey = "\(locator.bookFingerprint.canonicalKey):\(locator.canonicalHash)"
            self.locator = locator
            self.title = title
            self.createdAt = createdAt
            self.updatedAt = createdAt
        }
    }

    @Model
    final class Highlight {
        @Attribute(.unique) var highlightId: UUID

        /// Primitive sync key.
        private(set) var profileKey: String

        /// Locator marking the highlight range start (and range via charRange fields).
        /// Mutate via `updateLocator(_:)` — SwiftData `didSet` is unreliable.
        private(set) var locator: Locator

        /// Raw JSON bytes for the format-specific anchor.
        /// SwiftData stores/reads this as a simple Data? column, avoiding Codable
        /// enum decode crashes on legacy rows. Use the computed `anchor` property
        /// for typed access.
        var anchorData: Data?

        /// The highlighted text content.
        var selectedText: String

        /// User-chosen color name or hex.
        var color: String

        var note: String?
        var createdAt: Date
        var updatedAt: Date

        // MARK: - Computed Anchor

        /// Decoded anchor from `anchorData`. Returns nil when data is missing,
        /// empty, or corrupted — never crashes.
        @Transient var anchor: AnnotationAnchor? {
            guard let data = anchorData, !data.isEmpty else { return nil }
            return try? JSONDecoder().decode(AnnotationAnchor.self, from: data)
        }

        // MARK: - Explicit Sync

        /// Updates the locator and syncs the derived profileKey.
        /// Use this instead of setting `locator` directly, because
        /// SwiftData @Model classes do not reliably fire `didSet` observers.
        func updateLocator(_ newLocator: Locator) {
            locator = newLocator
            profileKey = "\(newLocator.bookFingerprint.canonicalKey):\(newLocator.canonicalHash)"
        }

        /// Updates the anchor for precise range restoration.
        /// Encodes the anchor to JSON bytes for safe SwiftData storage.
        func updateAnchor(_ newAnchor: AnnotationAnchor?) {
            if let newAnchor {
                anchorData = try? JSONEncoder().encode(newAnchor)
            } else {
                anchorData = nil
            }
            updatedAt = Date()
        }

        // MARK: - Relationship

        var book: Book?

        // MARK: - Init

        init(
            highlightId: UUID = UUID(),
            locator: Locator,
            selectedText: String,
            color: String = "yellow",
            note: String? = nil,
            anchor: AnnotationAnchor? = nil,
            createdAt: Date = Date()
        ) {
            self.highlightId = highlightId
            self.profileKey = "\(locator.bookFingerprint.canonicalKey):\(locator.canonicalHash)"
            self.locator = locator
            if let anchor {
                self.anchorData = try? JSONEncoder().encode(anchor)
            } else {
                self.anchorData = nil
            }
            self.selectedText = selectedText
            self.color = color
            self.note = note
            self.createdAt = createdAt
            self.updatedAt = createdAt
        }
    }

    @Model
    final class AnnotationNote {
        @Attribute(.unique) var annotationId: UUID

        /// Primitive sync key.
        private(set) var profileKey: String

        /// Mutate via `updateLocator(_:)` — SwiftData `didSet` is unreliable.
        private(set) var locator: Locator
        var content: String
        var createdAt: Date
        var updatedAt: Date

        // MARK: - Explicit Sync

        /// Updates the locator and syncs the derived profileKey.
        /// Use this instead of setting `locator` directly, because
        /// SwiftData @Model classes do not reliably fire `didSet` observers.
        func updateLocator(_ newLocator: Locator) {
            locator = newLocator
            profileKey = "\(newLocator.bookFingerprint.canonicalKey):\(newLocator.canonicalHash)"
        }

        // MARK: - Relationship

        var book: Book?

        // MARK: - Init

        init(
            annotationId: UUID = UUID(),
            locator: Locator,
            content: String,
            createdAt: Date = Date()
        ) {
            self.annotationId = annotationId
            self.profileKey = "\(locator.bookFingerprint.canonicalKey):\(locator.canonicalHash)"
            self.locator = locator
            self.content = content
            self.createdAt = createdAt
            self.updatedAt = createdAt
        }
    }

    @Model
    final class ReadingSession {
        @Attribute(.unique) var sessionId: UUID

        /// Primitive key for book association (matches Book.fingerprintKey).
        private(set) var bookFingerprintKey: String

        /// Mutate via `updateBookFingerprint(_:)` — SwiftData `didSet` is unreliable.
        private(set) var bookFingerprint: DocumentFingerprint

        var startedAt: Date
        var endedAt: Date?

        /// Duration in seconds. Always >= 0. Mutate via `updateDuration(_:)`.
        private(set) var durationSeconds: Int

        /// Pages read during this session. Always >= 0 when set. Mutate via `updatePagesRead(_:)`.
        private(set) var pagesRead: Int?

        /// Words read during this session. Always >= 0 when set. Mutate via `updateWordsRead(_:)`.
        private(set) var wordsRead: Int?

        /// Updates the book fingerprint and syncs the derived bookFingerprintKey.
        /// Use this instead of setting `bookFingerprint` directly, because
        /// SwiftData @Model classes do not reliably fire `didSet` observers.
        func updateBookFingerprint(_ newFingerprint: DocumentFingerprint) {
            bookFingerprint = newFingerprint
            bookFingerprintKey = newFingerprint.canonicalKey
        }

        /// Updates duration with non-negative clamping.
        /// Use this instead of setting `durationSeconds` directly, because
        /// SwiftData @Model classes do not reliably fire `didSet` observers.
        func updateDuration(_ newDuration: Int) {
            durationSeconds = max(0, newDuration)
        }

        /// Updates pages read with non-negative clamping.
        func updatePagesRead(_ newPages: Int?) {
            pagesRead = newPages.map { max(0, $0) }
        }

        /// Updates words read with non-negative clamping.
        func updateWordsRead(_ newWords: Int?) {
            wordsRead = newWords.map { max(0, $0) }
        }

        var startLocator: Locator?
        var endLocator: Locator?
        var deviceId: String
        var isRecovered: Bool

        /// Whether the session has valid temporal ordering.
        var hasValidTimeline: Bool {
            guard let endedAt else { return true }
            return endedAt >= startedAt
        }

        // MARK: - Init

        init(
            sessionId: UUID = UUID(),
            bookFingerprint: DocumentFingerprint,
            startedAt: Date = Date(),
            endedAt: Date? = nil,
            durationSeconds: Int = 0,
            pagesRead: Int? = nil,
            wordsRead: Int? = nil,
            startLocator: Locator? = nil,
            endLocator: Locator? = nil,
            deviceId: String = "",
            isRecovered: Bool = false
        ) {
            self.sessionId = sessionId
            self.bookFingerprintKey = bookFingerprint.canonicalKey
            self.bookFingerprint = bookFingerprint
            self.startedAt = startedAt
            // Clamp invalid timeline: endedAt must not precede startedAt.
            if let end = endedAt, end < startedAt {
                self.endedAt = startedAt
            } else {
                self.endedAt = endedAt
            }
            self.durationSeconds = max(0, durationSeconds)
            self.pagesRead = pagesRead.map { max(0, $0) }
            self.wordsRead = wordsRead.map { max(0, $0) }
            self.startLocator = startLocator
            self.endLocator = endLocator
            self.deviceId = deviceId
            self.isRecovered = isRecovered
        }
    }

    @Model
    final class ReadingStats {
        /// Primitive unique key matching Book.fingerprintKey.
        @Attribute(.unique) var bookFingerprintKey: String

        var bookFingerprint: DocumentFingerprint
        var totalReadingSeconds: Int
        var sessionCount: Int
        var lastReadAt: Date?
        var averagePagesPerHour: Double?
        var averageWordsPerMinute: Double?
        var totalPagesRead: Int?
        var totalWordsRead: Int?
        var longestSessionSeconds: Int

        // MARK: - Init

        init(
            bookFingerprint: DocumentFingerprint,
            totalReadingSeconds: Int = 0,
            sessionCount: Int = 0,
            lastReadAt: Date? = nil,
            averagePagesPerHour: Double? = nil,
            averageWordsPerMinute: Double? = nil,
            totalPagesRead: Int? = nil,
            totalWordsRead: Int? = nil,
            longestSessionSeconds: Int = 0
        ) {
            self.bookFingerprintKey = bookFingerprint.canonicalKey
            self.bookFingerprint = bookFingerprint
            self.totalReadingSeconds = max(0, totalReadingSeconds)
            self.sessionCount = max(0, sessionCount)
            self.lastReadAt = lastReadAt
            self.averagePagesPerHour = averagePagesPerHour
            self.averageWordsPerMinute = averageWordsPerMinute
            self.totalPagesRead = totalPagesRead.map { max(0, $0) }
            self.totalWordsRead = totalWordsRead.map { max(0, $0) }
            self.longestSessionSeconds = max(0, longestSessionSeconds)
        }

        // MARK: - Recomputation

        /// Recomputes all aggregate fields from the given sessions.
        /// Idempotent — safe to call repeatedly.
        /// Sanitizes input: negative durations/counts are clamped to 0.
        func recompute(from sessions: [ReadingSession]) {
            let validSessions = sessions.filter { $0.bookFingerprintKey == bookFingerprintKey }

            sessionCount = validSessions.count

            // Safe accumulation: clamp negatives and use Int64 to avoid overflow
            var totalSeconds: Int64 = 0
            var maxSeconds = 0
            for session in validSessions {
                let clamped = max(0, session.durationSeconds)
                totalSeconds += Int64(clamped)
                maxSeconds = max(maxSeconds, clamped)
            }
            totalReadingSeconds = Int(min(totalSeconds, Int64(Int.max)))
            longestSessionSeconds = maxSeconds
            lastReadAt = validSessions.compactMap(\.endedAt).max() ?? validSessions.map(\.startedAt).max()

            let pages = validSessions.compactMap(\.pagesRead).map { max(0, $0) }
            totalPagesRead = pages.isEmpty ? nil : pages.reduce(0) { result, val in
                let (sum, overflow) = result.addingReportingOverflow(val)
                return overflow ? Int.max : sum
            }

            let words = validSessions.compactMap(\.wordsRead).map { max(0, $0) }
            totalWordsRead = words.isEmpty ? nil : words.reduce(0) { result, val in
                let (sum, overflow) = result.addingReportingOverflow(val)
                return overflow ? Int.max : sum
            }

            // Averages
            let totalHours = Double(totalReadingSeconds) / 3600.0
            if let totalPages = totalPagesRead, totalHours > 0 {
                averagePagesPerHour = Double(totalPages) / totalHours
            } else {
                averagePagesPerHour = nil
            }

            let totalMinutes = Double(totalReadingSeconds) / 60.0
            if let totalWords = totalWordsRead, totalMinutes > 0 {
                averageWordsPerMinute = Double(totalWords) / totalMinutes
            } else {
                averageWordsPerMinute = nil
            }
        }
    }

    @Model
    final class BookCollection {
        // MARK: - Identity

        /// Unique collection name. Enforced at the application layer
        /// (SwiftData cannot enforce unique on non-primitive Codable).
        var name: String

        /// When the collection was created.
        var createdAt: Date

        // MARK: - Relationships

        /// Books in this collection. Nullify on delete: removing a collection
        /// does not remove its books.
        @Relationship(deleteRule: .nullify, inverse: \Book.bookCollections)
        var books: [Book]

        // MARK: - Init

        init(name: String, createdAt: Date = Date()) {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            self.name = String(trimmed.prefix(100))
            self.createdAt = createdAt
            self.books = []
        }

        // MARK: - Validation

        /// Validates that the collection name is non-empty after trimming.
        static func validateName(_ name: String) -> Bool {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty
        }
    }

    @Model
    final class BookSource {
        // MARK: - Identity

        /// Unique source identifier — the base URL of the content source.
        @Attribute(.unique) var sourceURL: String

        /// Human-readable display name for the source.
        var sourceName: String

        /// Optional grouping label for organizing sources.
        var sourceGroup: String?

        /// Source content type: 0=text, 1=audio, 2=image, 3=file.
        var sourceType: Int

        /// Whether this source is active for searches.
        var enabled: Bool

        // MARK: - Configuration

        /// URL template for search. Uses `{{key}}` as keyword placeholder.
        var searchURL: String?

        /// JSON string for custom HTTP headers (User-Agent, Cookie, etc.).
        var header: String?

        // MARK: - Rule Data (JSON blobs)

        /// Raw JSON bytes for search extraction rules.
        var ruleSearchData: Data?

        /// Raw JSON bytes for book info extraction rules.
        var ruleBookInfoData: Data?

        /// Raw JSON bytes for TOC extraction rules.
        var ruleTocData: Data?

        /// Raw JSON bytes for content extraction rules.
        var ruleContentData: Data?

        // MARK: - Compatibility

        /// Compatibility level with Shpindle's rule engine: "Full", "Limited", "Unsupported".
        /// - Full: CSS selectors + regex only (all rules supported).
        /// - Limited: Contains XPath-only rules (deferred; source imported but flagged).
        /// - Unsupported: Requires JS execution (imported but marked non-functional).
        var compatibilityLevel: String?

        // MARK: - Metadata

        /// When this source was last updated (import or edit).
        var lastUpdateTime: Date?

        /// User-defined ordering position.
        var customOrder: Int

        // MARK: - Init

        init(
            sourceURL: String,
            sourceName: String,
            sourceGroup: String? = nil,
            sourceType: Int = 0,
            enabled: Bool = true,
            searchURL: String? = nil,
            header: String? = nil,
            customOrder: Int = 0
        ) {
            self.sourceURL = sourceURL
            self.sourceName = sourceName
            self.sourceGroup = sourceGroup
            self.sourceType = sourceType
            self.enabled = enabled
            self.searchURL = searchURL
            self.header = header
            self.customOrder = customOrder
        }
    }

    @Model
    final class ContentReplacementRule {
        @Attribute(.unique) var ruleId: UUID

        /// The search pattern (plain string or regex).
        var pattern: String

        /// The replacement string. Supports regex group references ($1, $2) when isRegex.
        var replacement: String

        /// Whether the pattern is a regular expression.
        var isRegex: Bool

        /// Scope: empty string = global, non-empty = book fingerprint key.
        var scopeKey: String

        /// Whether this rule is active.
        var enabled: Bool

        /// Sort order — lower runs first.
        var order: Int

        /// User-visible label/note.
        var label: String

        /// Creation date.
        var createdAt: Date

        init(
            ruleId: UUID = UUID(),
            pattern: String,
            replacement: String,
            isRegex: Bool = false,
            scopeKey: String = "",
            enabled: Bool = true,
            order: Int = 0,
            label: String = "",
            createdAt: Date = Date()
        ) {
            self.ruleId = ruleId
            self.pattern = pattern
            self.replacement = replacement
            self.isRegex = isRegex
            self.scopeKey = scopeKey
            self.enabled = enabled
            self.order = order
            self.label = label
            self.createdAt = createdAt
        }
    }
}

extension SchemaV11.ContentReplacementRule {
    /// Whether this is a global rule (applies to all books).
    var isGlobal: Bool { scopeKey.isEmpty }

    /// Whether this rule applies to a given book fingerprint key.
    func appliesTo(bookKey: String) -> Bool {
        isGlobal || scopeKey == bookKey
    }
}
