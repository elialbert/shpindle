// Purpose: Core book model for the library. Stores metadata, fingerprint, and import provenance.
//
// Key decisions:
// - fingerprintKey is the canonical primitive sync key (@Attribute(.unique)).
// - SwiftData cannot enforce uniqueness on Codable structs, so fingerprint
//   is stored both as a Codable struct (for domain logic) and as a primitive key.
// - format and fileByteCount are stored separately for indexing but derived from
//   fingerprint at init time. They must not be mutated independently.
// - coverImagePath stores a file path reference instead of inline blob data
//   to avoid memory/store pressure with large images.
// - seriesName/seriesIndex are inline fields for series grouping (no separate entity).

import Foundation
import SwiftData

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

    /// Total page count (meaningful for PDF; estimated for reflowable).
    var totalPageCount: Int?

    // MARK: - Relationships

    @Relationship(deleteRule: .cascade) var readingPosition: ReadingPosition?
    @Relationship(deleteRule: .cascade) var bookmarks: [Bookmark]
    @Relationship(deleteRule: .cascade) var highlights: [Highlight]
    @Relationship(deleteRule: .cascade) var annotations: [AnnotationNote]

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
        self.sourceCanonicalKey = sourceCanonicalKey
        self.bookmarks = []
        self.highlights = []
        self.annotations = []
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
