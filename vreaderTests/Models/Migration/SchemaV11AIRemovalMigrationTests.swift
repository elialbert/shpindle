// Purpose: task 0009 — SchemaV11 drops the AI entities (`ChatSession`,
// `ChapterTranslation`) and `Book.chatSessions`. These tests upgrade a REAL
// disk-backed store written with the frozen pre-0009 shape (SchemaV10 and
// SchemaV9, both built from `SchemaV10.*` legacy types) and reopen it the way
// the app does (`ModelContainerFactory` + `VReaderMigrationPlan`). The library
// must open and books, positions and annotations must survive.
//
// Why: the first cut of task 0009 edited the historical schemas in place, so no
// source schema matched an existing store and the container failed to open.
// Tests that built their "old" store from the rewritten definitions could not
// see it; these seed with the frozen legacy types instead.
//
// @coordinates-with: SchemaV11.swift, Legacy/SchemaV10+Models.swift,
//   Legacy/SchemaV10+AIModels.swift, SchemaV1.swift (VReaderMigrationPlan),
//   ModelContainerFactory.swift

import Foundation
import SwiftData
import Testing
@testable import vreader

@Suite("SchemaV11 AI-removal migration (task 0009)")
struct SchemaV11AIRemovalMigrationTests {

    private static let fp = DocumentFingerprint(
        contentSHA256: String(repeating: "9", count: 64), fileByteCount: 8192, format: .epub)

    private static let locator = Locator(
        bookFingerprint: fp, href: "ch4.xhtml", progression: 0.42, totalProgression: 0.61,
        cfi: nil, page: nil, charOffsetUTF16: 120, charRangeStartUTF16: nil,
        charRangeEndUTF16: nil, textQuote: "the quoted passage", textContextBefore: nil,
        textContextAfter: nil)

    private static let annotationId = UUID()

    // MARK: - Helpers

    private func makeStoreURL() throws -> (dir: URL, store: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("v11-ai-removal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (dir, dir.appendingPathComponent("default.store"))
    }

    /// Writes a pre-0009 store: a book with a position, an annotation, a
    /// highlight, a bookmark, a collection, an AI conversation linked to the
    /// book and a cached chapter translation.
    private func seedLegacyStore(at url: URL, models: [any PersistentModel.Type]) throws {
        let container = try ModelContainer(
            for: Schema(models), configurations: [ModelConfiguration(url: url)])
        let ctx = ModelContext(container)
        let provenance = ImportProvenance(
            source: .filesApp, importedAt: Date(timeIntervalSince1970: 1_700_000_000),
            originalURLBookmarkData: nil)
        let book = SchemaV10.Book(fingerprint: Self.fp, title: "Upgraded Book", provenance: provenance)
        book.author = "A. Author"
        book.readingPosition = SchemaV10.ReadingPosition(locator: Self.locator, deviceId: "dev-legacy")
        book.annotations.append(SchemaV10.AnnotationNote(
            annotationId: Self.annotationId, locator: Self.locator, content: "keep this note"))
        book.highlights.append(SchemaV10.Highlight(locator: Self.locator, selectedText: "the quoted passage"))
        book.bookmarks.append(SchemaV10.Bookmark(locator: Self.locator))
        let messages = #"{"version":1,"messages":[{"role":"user","content":"hi"},{"role":"assistant","content":"hello"}]}"#
        book.chatSessions.append(SchemaV10.ChatSession(
            bookFingerprintKey: Self.fp.canonicalKey, title: "Old chat",
            messagesData: Data(messages.utf8), lastMessageSnippet: "hello", messageCount: 2))
        ctx.insert(book)
        let collection = SchemaV10.BookCollection(name: "Shelf")
        ctx.insert(collection)
        collection.books.append(book)
        ctx.insert(SchemaV10.ChapterTranslation(
            lookupKey: "\(Self.fp.canonicalKey)|ch4|fr|v1", bookFingerprintKey: Self.fp.canonicalKey,
            unitStorageKey: "ch4", targetLanguage: "fr", providerProfileID: UUID(),
            promptVersion: "v1", translatedJSON: "[\"bonjour\"]", sourceParagraphCount: 1))
        try ctx.save()

        #expect(try ctx.fetchCount(FetchDescriptor<SchemaV10.ChatSession>()) == 1)
    }

    /// Opens the store the way the app does: the store file exists, so the
    /// factory applies `VReaderMigrationPlan`.
    private func openAsApp(_ url: URL) throws -> ModelContainer {
        let config = ModelConfiguration(url: url)
        #expect(ModelContainerFactory.shouldApplyMigrationPlan(storeURL: config.url))
        return try ModelContainerFactory.makeContainer(
            schema: Schema(SchemaV12.models), configuration: config)
    }

    private func expectLibrarySurvived(_ container: ModelContainer) async throws {
        let ctx = ModelContext(container)
        let books = try ctx.fetch(FetchDescriptor<Book>())
        #expect(books.count == 1)
        let book = try #require(books.first)
        #expect(book.fingerprintKey == Self.fp.canonicalKey)
        #expect(book.title == "Upgraded Book")
        #expect(book.author == "A. Author")

        let position = try #require(book.readingPosition)
        #expect(position.locator.canonicalHash == Self.locator.canonicalHash)
        #expect(position.locator.href == "ch4.xhtml")
        #expect(position.deviceId == "dev-legacy")

        #expect(book.annotations.count == 1)
        let note = try #require(book.annotations.first)
        #expect(note.annotationId == Self.annotationId)
        #expect(note.content == "keep this note")
        #expect(note.locator.canonicalHash == Self.locator.canonicalHash)

        #expect(book.highlights.map(\.selectedText) == ["the quoted passage"])
        #expect(book.bookmarks.count == 1)
        #expect(book.bookCollections.map(\.name) == ["Shelf"])

        #expect(try ctx.fetchCount(FetchDescriptor<ReadingPosition>()) == 1)
        #expect(try ctx.fetchCount(FetchDescriptor<AnnotationNote>()) == 1)

        // The app reads through PersistenceActor; it must see the book too.
        let persistence = PersistenceActor(modelContainer: container)
        let record = try await persistence.findBook(byFingerprintKey: Self.fp.canonicalKey)
        #expect(record?.title == "Upgraded Book")
    }

    // MARK: - Structure

    @Test func v11FollowsV10WithOneLightweightStage() throws {
        let names = VReaderMigrationPlan.schemas.map { String(describing: $0) }
        let v10 = try #require(names.firstIndex(of: String(describing: SchemaV10.self)))
        let v11 = try #require(names.firstIndex(of: String(describing: SchemaV11.self)))
        #expect(v10 + 1 == v11)
        #expect(names.last == String(describing: SchemaV12.self))
        #expect(SchemaV11.versionIdentifier == Schema.Version(11, 0, 0))
        #expect(VReaderMigrationPlan.stages.count == 2)
    }

    @Test func legacyV10StillDescribesTheAIEntitiesAndBookChatSessions() throws {
        let schema = Schema(SchemaV10.models)
        let names = Set(schema.entities.map(\.name))
        #expect(names.contains("ChatSession"))
        #expect(names.contains("ChapterTranslation"))
        let book = try #require(schema.entities.first { $0.name == "Book" })
        #expect(book.relationships.map(\.name).contains("chatSessions"))
    }

    @Test func v11DropsTheAIEntitiesAndBookChatSessions() throws {
        let schema = Schema(SchemaV11.models)
        let names = Set(schema.entities.map(\.name))
        #expect(!names.contains("ChatSession"))
        #expect(!names.contains("ChapterTranslation"))
        let book = try #require(schema.entities.first { $0.name == "Book" })
        #expect(!book.relationships.map(\.name).contains("chatSessions"))
    }

    // MARK: - Disk-backed upgrades

    @Test func v10StoreWithAIRowsUpgradesAndKeepsLibrary() async throws {
        let (dir, url) = try makeStoreURL()
        defer { try? FileManager.default.removeItem(at: dir) }
        try seedLegacyStore(at: url, models: SchemaV10.models)

        let container = try openAsApp(url)
        try await expectLibrarySurvived(container)
    }

    @Test func v9StoreWithAIRowsUpgradesAndKeepsLibrary() async throws {
        let (dir, url) = try makeStoreURL()
        defer { try? FileManager.default.removeItem(at: dir) }
        try seedLegacyStore(at: url, models: SchemaV9.models)

        let container = try openAsApp(url)
        try await expectLibrarySurvived(container)
    }

    @Test func upgradedStoreReopensOnSecondLaunch() async throws {
        let (dir, url) = try makeStoreURL()
        defer { try? FileManager.default.removeItem(at: dir) }
        try seedLegacyStore(at: url, models: SchemaV10.models)

        do { _ = try openAsApp(url) }   // first post-update launch migrates
        let container = try openAsApp(url)   // later launch: already V11
        try await expectLibrarySurvived(container)
    }
}
