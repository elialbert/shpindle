import Foundation
import SwiftData
import Testing
@testable import Shpindle

@Suite("Schema V13 to V14 migration (task 92)")
struct SchemaV14MigrationTests {
    private let fingerprint = DocumentFingerprint(
        contentSHA256: String(repeating: "c", count: 64), fileByteCount: 4096, format: .epub
    )

    @Test func diskStoreKeepsDataAndAddsPositionState() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = ModelConfiguration(url: directory.appendingPathComponent("default.store"))

        do {
            let context = ModelContext(try ModelContainer(
                for: Schema(SchemaV13.models), configurations: [configuration]
            ))
            let book = Book(
                fingerprint: fingerprint, title: "Kept", author: nil, coverImagePath: nil,
                provenance: ImportProvenance(source: .filesApp, importedAt: Date(), originalURLBookmarkData: nil)
            )
            context.insert(book)
            let locator = Locator(
                bookFingerprint: fingerprint, href: "ch1.xhtml", progression: 0.5, totalProgression: 0.25,
                cfi: nil, page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
                textQuote: nil, textContextBefore: nil, textContextAfter: nil
            )
            let position = ReadingPosition(locator: locator, updatedAt: Date(), deviceId: "device")
            position.book = book
            book.readingPosition = position
            context.insert(position)
            context.insert(ShpindexSyncedBook(bookId: "book-1", fingerprintKey: fingerprint.canonicalKey, rev: 4))
            context.insert(InkSyncState(stateKey: "account:acct", syncCursor: "cursor", headRev: 9))
            try context.save()
        }

        let container = try ModelContainerFactory.makeContainer(
            schema: Schema(SchemaV14.models), configuration: configuration
        )
        #expect(container.schema.entities.map(\.name).contains("ShpindexPositionState"))
        let context = ModelContext(container)
        let books = try context.fetch(FetchDescriptor<Book>())
        #expect(books.map(\.title) == ["Kept"])
        #expect(books.first?.readingPosition?.locator.totalProgression == 0.25)
        #expect(try context.fetch(FetchDescriptor<ShpindexSyncedBook>()).map(\.rev) == [4])
        #expect(try context.fetch(FetchDescriptor<InkSyncState>()).map(\.syncCursor) == ["cursor"])
        #expect(try context.fetchCount(FetchDescriptor<ShpindexPositionState>()) == 0)

        context.insert(ShpindexPositionState(bookId: "book-1"))
        try context.save()
        #expect(try context.fetch(FetchDescriptor<ShpindexPositionState>()).map(\.serverRev) == [0])
    }
}
