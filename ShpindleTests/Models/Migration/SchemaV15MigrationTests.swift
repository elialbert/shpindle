import Foundation
import SwiftData
import Testing
@testable import Shpindle

@Suite("Schema V14 to V15 migration (task 0095)")
struct SchemaV15MigrationTests {
    private let fingerprint = DocumentFingerprint(
        contentSHA256: String(repeating: "e", count: 64), fileByteCount: 4096, format: .epub
    )

    @Test func diskStoreKeepsAnnotationsAndAddsSyncState() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = ModelConfiguration(url: directory.appendingPathComponent("default.store"))
        let highlightId = UUID()

        do {
            let context = ModelContext(try ModelContainer(
                for: Schema(SchemaV14.models), configurations: [configuration]
            ))
            let book = Book(
                fingerprint: fingerprint, title: "Kept", author: nil, coverImagePath: nil,
                provenance: ImportProvenance(source: .filesApp, importedAt: Date(), originalURLBookmarkData: nil)
            )
            context.insert(book)
            let locator = Locator(
                bookFingerprint: fingerprint, href: "ch1.xhtml", progression: 0.5, totalProgression: 0.25,
                cfi: nil, page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
                textQuote: "quote", textContextBefore: nil, textContextAfter: nil
            )
            let highlight = Highlight(highlightId: highlightId, locator: locator, selectedText: "quote", color: "pink")
            highlight.book = book
            context.insert(highlight)
            let bookmark = Bookmark(locator: locator, title: "Mark")
            bookmark.book = book
            context.insert(bookmark)
            context.insert(ShpindexPositionState(bookId: "book-1"))
            context.insert(InkSyncState(stateKey: "account:acct", syncCursor: "cursor", headRev: 9))
            try context.save()
        }

        let container = try ModelContainerFactory.makeContainer(
            schema: Schema(SchemaV15.models), configuration: configuration
        )
        let names = container.schema.entities.map(\.name)
        #expect(names.contains("ShpindexAnnotationState"))
        #expect(names.contains("ShpindexAnnotationBackfill"))
        let context = ModelContext(container)
        let highlights = try context.fetch(FetchDescriptor<Highlight>())
        #expect(highlights.map(\.highlightId) == [highlightId])
        #expect(highlights.first?.color == "pink")
        #expect(try context.fetch(FetchDescriptor<Bookmark>()).map(\.title) == ["Mark"])
        #expect(try context.fetchCount(FetchDescriptor<ShpindexPositionState>()) == 1)
        #expect(try context.fetch(FetchDescriptor<InkSyncState>()).map(\.syncCursor) == ["cursor"])
        // Upgraded annotations have no sync state yet: the first sync backfills them.
        #expect(try context.fetchCount(FetchDescriptor<ShpindexAnnotationState>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<ShpindexAnnotationBackfill>()) == 0)

        context.insert(ShpindexAnnotationState(
            annotationId: highlightId, kind: "highlight", bookFingerprintKey: fingerprint.canonicalKey, fileSha256: nil
        ))
        try context.save()
        #expect(try context.fetch(FetchDescriptor<ShpindexAnnotationState>()).map(\.serverRev) == [0])
    }
}
