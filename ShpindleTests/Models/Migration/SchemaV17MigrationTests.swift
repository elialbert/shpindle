import Foundation
import SwiftData
import Testing
@testable import Shpindle

@Suite("Schema V16 to V17 migration (task 0219)")
struct SchemaV17MigrationTests {

    @Test func diskStoreKeepsRowsAndAddsUpdateEntries() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = ModelConfiguration(url: directory.appendingPathComponent("default.store"))

        do {
            let context = ModelContext(try ModelContainer(
                for: Schema(SchemaV16.models), configurations: [configuration]
            ))
            context.insert(ShpindexPositionState(bookId: "book-1"))
            context.insert(InkSyncState(stateKey: "account:acct", syncCursor: "cursor", headRev: 9))
            try context.save()
        }

        let container = try ModelContainerFactory.makeContainer(
            schema: Schema(SchemaV17.models), configuration: configuration
        )
        #expect(container.schema.entities.map(\.name).contains("UpdateEntry"))
        let context = ModelContext(container)
        #expect(try context.fetch(FetchDescriptor<ShpindexPositionState>()).map(\.bookId) == ["book-1"])
        #expect(try context.fetch(FetchDescriptor<InkSyncState>()).map(\.syncCursor) == ["cursor"])
        #expect(try context.fetchCount(FetchDescriptor<UpdateEntry>()) == 0)

        context.insert(UpdateEntry(
            kind: .sharedBook, bookServerId: "b", fingerprintKey: nil, title: "T", detail: "d", createdAt: Date()
        ))
        try context.save()
        #expect(try context.fetchCount(FetchDescriptor<UpdateEntry>()) == 1)
    }
}
