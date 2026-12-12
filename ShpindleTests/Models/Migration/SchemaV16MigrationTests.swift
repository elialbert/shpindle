import Foundation
import SwiftData
import Testing
@testable import Shpindle

@Suite("Schema V15 to V16 migration (task 0101)")
struct SchemaV16MigrationTests {

    @Test func diskStoreKeepsPositionStateAndAddsOffers() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = ModelConfiguration(url: directory.appendingPathComponent("default.store"))

        do {
            let context = ModelContext(try ModelContainer(
                for: Schema(SchemaV15.models), configurations: [configuration]
            ))
            let state = ShpindexPositionState(bookId: "book-1")
            state.serverRev = 7
            state.pendingOpId = UUID()
            context.insert(state)
            context.insert(InkSyncState(stateKey: "account:acct", syncCursor: "cursor", headRev: 9))
            try context.save()
        }

        let container = try ModelContainerFactory.makeContainer(
            schema: Schema(SchemaV16.models), configuration: configuration
        )
        #expect(container.schema.entities.map(\.name).contains("ShpindexPositionOffer"))
        let context = ModelContext(container)
        let states = try context.fetch(FetchDescriptor<ShpindexPositionState>())
        #expect(states.map(\.serverRev) == [7])
        #expect(states.first?.pendingOpId != nil)
        #expect(try context.fetch(FetchDescriptor<InkSyncState>()).map(\.syncCursor) == ["cursor"])
        #expect(try context.fetchCount(FetchDescriptor<ShpindexPositionOffer>()) == 0)

        let offer = ShpindexPositionOffer(bookId: "book-1")
        offer.rev = 8
        offer.locatorData = Data(#"{"href":"ch1.xhtml"}"#.utf8)
        context.insert(offer)
        try context.save()
        #expect(try context.fetch(FetchDescriptor<ShpindexPositionOffer>()).first?.isOpen == true)
    }
}
