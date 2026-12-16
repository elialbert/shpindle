import Foundation
import SwiftData
import Testing
@testable import Shpindle

@Suite("Schema V17 to V18 migration (task 0227)")
struct SchemaV18MigrationTests {

    @Test func diskStoreKeepsHighlightsAndAddsReplyLinks() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = ModelConfiguration(url: directory.appendingPathComponent("default.store"))
        let fingerprint = PersistenceTestHelper.makeFingerprint()
        let highlightId: UUID

        do {
            let v17Container = try ModelContainer(for: Schema(SchemaV17.models), configurations: [configuration])
            _ = try await PersistenceTestHelper.insertBook(
                persistence: PersistenceActor(modelContainer: v17Container),
                sha: fingerprint.contentSHA256, byteCount: fingerprint.fileByteCount)
            let context = ModelContext(v17Container)
            let book = try #require(try context.fetch(FetchDescriptor<Book>()).first)
            let locator = Shpindle.Locator(
                bookFingerprint: fingerprint, href: "ch1.xhtml", progression: 0.1, totalProgression: 0.1,
                cfi: nil, page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
                textQuote: "old words", textContextBefore: nil, textContextAfter: nil)
            let highlight = Highlight(locator: locator, selectedText: "old words", note: "kept")
            highlight.book = book
            context.insert(highlight)
            try context.save()
            highlightId = highlight.highlightId
        }

        let container = try ModelContainerFactory.makeContainer(
            schema: Schema(SchemaV18.models), configuration: configuration)
        #expect(container.schema.entities.map(\.name).contains("HighlightReplyLink"))
        let store = PersistenceActor(modelContainer: container)
        let rows = try await store.fetchHighlights(forBookWithKey: fingerprint.canonicalKey)
        #expect(rows.map(\.highlightId) == [highlightId])
        #expect(rows.first?.note == "kept")
        #expect(rows.first?.replyTo == nil)
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<HighlightReplyLink>()) == 0)
    }
}
