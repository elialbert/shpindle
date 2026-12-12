// Purpose: FROZEN legacy model definitions for SchemaV10 — the exact on-disk
// shape every store written by a pre-0009 build has (including the AI-era
// `ChatSession` and `ChapterTranslation` entities and `Book.chatSessions`).
//
// Why frozen: SwiftData can only migrate a store when the migration plan holds
// a source schema whose entity hashes match the store. Before task 0009 every
// SchemaV1–V10 pointed at the LIVE model classes, so on origin/main they all
// resolved to this shape (minus whichever entities a version did not list).
// Task 0009 removed the AI entities from the live models; without this frozen
// copy no schema in the plan would match an existing store, the container
// would fail to open and the library would be inaccessible.
//
// Rules:
// - NEVER edit the stored properties, attribute options or relationships here.
//   They must stay identical to the pre-0009 live models
//   (`git show 82b507b2:Shpindle/Models/<Model>.swift`).
// - Only stored shape matters: methods, @Transient accessors and doc comments
//   of the live models are intentionally omitted.
// - App code must not use these types; they exist only for
//   `ShpindleMigrationPlan` and migration tests.
//
// @coordinates-with: SchemaV10.swift, SchemaV11.swift, SchemaV1.swift
//   (ShpindleMigrationPlan), SchemaV10+AIModels.swift

import Foundation
import SwiftData

extension SchemaV10 {

    @Model
    final class Book {
        @Attribute(.unique) var fingerprintKey: String
        var fingerprint: DocumentFingerprint
        var title: String
        var author: String?
        var coverImagePath: String?
        var format: String
        var fileByteCount: Int64
        var detectedEncoding: String?
        var originalExtension: String?
        var sourceCanonicalKey: String?
        var fileState: String = BookFileState.local.rawValue
        var blobPath: String?
        var provenance: ImportProvenance
        var addedAt: Date
        var lastOpenedAt: Date?
        var isFavorite: Bool
        var tags: [String]
        var seriesName: String?
        var seriesIndex: Int?
        var totalWordCount: Int?
        var totalPageCount: Int?
        var totalTextLengthUTF16: Int?

        @Relationship(deleteRule: .cascade) var readingPosition: ReadingPosition?
        @Relationship(deleteRule: .cascade) var bookmarks: [Bookmark]
        @Relationship(deleteRule: .cascade) var highlights: [Highlight]
        @Relationship(deleteRule: .cascade) var annotations: [AnnotationNote]
        @Relationship(deleteRule: .cascade) var chatSessions: [ChatSession]

        var bookCollections: [BookCollection]

        init(fingerprint: DocumentFingerprint, title: String, provenance: ImportProvenance, addedAt: Date = Date()) {
            self.fingerprintKey = fingerprint.canonicalKey
            self.fingerprint = fingerprint
            self.title = title
            self.format = fingerprint.format.rawValue
            self.fileByteCount = fingerprint.fileByteCount
            self.provenance = provenance
            self.addedAt = addedAt
            self.isFavorite = false
            self.tags = []
            self.bookmarks = []
            self.highlights = []
            self.annotations = []
            self.chatSessions = []
            self.bookCollections = []
        }
    }

    @Model
    final class ReadingPosition {
        var locatorHash: String
        var locator: Locator
        var vreaderLocatorData: Data?
        var updatedAt: Date
        var deviceId: String
        var book: Book?

        init(locator: Locator, updatedAt: Date = Date(), deviceId: String = "") {
            self.locatorHash = locator.canonicalHash
            self.locator = locator
            self.updatedAt = updatedAt
            self.deviceId = deviceId
        }
    }

    @Model
    final class Bookmark {
        @Attribute(.unique) var bookmarkId: UUID
        var profileKey: String
        var locator: Locator
        var title: String?
        var createdAt: Date
        var updatedAt: Date
        var book: Book?

        init(locator: Locator, createdAt: Date = Date()) {
            self.bookmarkId = UUID()
            self.profileKey = "\(locator.bookFingerprint.canonicalKey):\(locator.canonicalHash)"
            self.locator = locator
            self.createdAt = createdAt
            self.updatedAt = createdAt
        }
    }

    @Model
    final class Highlight {
        @Attribute(.unique) var highlightId: UUID
        var profileKey: String
        var locator: Locator
        var anchorData: Data?
        var selectedText: String
        var color: String
        var note: String?
        var createdAt: Date
        var updatedAt: Date
        var book: Book?

        init(locator: Locator, selectedText: String, color: String = "yellow", createdAt: Date = Date()) {
            self.highlightId = UUID()
            self.profileKey = "\(locator.bookFingerprint.canonicalKey):\(locator.canonicalHash)"
            self.locator = locator
            self.selectedText = selectedText
            self.color = color
            self.createdAt = createdAt
            self.updatedAt = createdAt
        }
    }

    @Model
    final class AnnotationNote {
        @Attribute(.unique) var annotationId: UUID
        var profileKey: String
        var locator: Locator
        var content: String
        var createdAt: Date
        var updatedAt: Date
        var book: Book?

        init(annotationId: UUID = UUID(), locator: Locator, content: String, createdAt: Date = Date()) {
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
        var bookFingerprintKey: String
        var bookFingerprint: DocumentFingerprint
        var startedAt: Date
        var endedAt: Date?
        var durationSeconds: Int
        var pagesRead: Int?
        var wordsRead: Int?
        var startLocator: Locator?
        var endLocator: Locator?
        var deviceId: String
        var isRecovered: Bool

        init(bookFingerprint: DocumentFingerprint, startedAt: Date = Date()) {
            self.sessionId = UUID()
            self.bookFingerprintKey = bookFingerprint.canonicalKey
            self.bookFingerprint = bookFingerprint
            self.startedAt = startedAt
            self.durationSeconds = 0
            self.deviceId = ""
            self.isRecovered = false
        }
    }

    @Model
    final class ReadingStats {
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

        init(bookFingerprint: DocumentFingerprint) {
            self.bookFingerprintKey = bookFingerprint.canonicalKey
            self.bookFingerprint = bookFingerprint
            self.totalReadingSeconds = 0
            self.sessionCount = 0
            self.longestSessionSeconds = 0
        }
    }

    @Model
    final class BookCollection {
        var name: String
        var createdAt: Date
        @Relationship(deleteRule: .nullify, inverse: \Book.bookCollections)
        var books: [Book]

        init(name: String, createdAt: Date = Date()) {
            self.name = name
            self.createdAt = createdAt
            self.books = []
        }
    }

    @Model
    final class BookSource {
        @Attribute(.unique) var sourceURL: String
        var sourceName: String
        var sourceGroup: String?
        var sourceType: Int
        var enabled: Bool
        var searchURL: String?
        var header: String?
        var ruleSearchData: Data?
        var ruleBookInfoData: Data?
        var ruleTocData: Data?
        var ruleContentData: Data?
        var compatibilityLevel: String?
        var lastUpdateTime: Date?
        var customOrder: Int

        init(sourceURL: String, sourceName: String) {
            self.sourceURL = sourceURL
            self.sourceName = sourceName
            self.sourceType = 0
            self.enabled = true
            self.customOrder = 0
        }
    }

    @Model
    final class ContentReplacementRule {
        @Attribute(.unique) var ruleId: UUID
        var pattern: String
        var replacement: String
        var isRegex: Bool
        var scopeKey: String
        var enabled: Bool
        var order: Int
        var label: String
        var createdAt: Date

        init(pattern: String, replacement: String, createdAt: Date = Date()) {
            self.ruleId = UUID()
            self.pattern = pattern
            self.replacement = replacement
            self.isRegex = false
            self.scopeKey = ""
            self.enabled = true
            self.order = 0
            self.label = ""
            self.createdAt = createdAt
        }
    }
}
