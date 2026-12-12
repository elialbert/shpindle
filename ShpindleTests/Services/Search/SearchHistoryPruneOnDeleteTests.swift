// Purpose: Task 0168 — deleting a book through the production path
// (LibraryViewModel -> PersistenceActor.deleteBook) removes its local
// "recent searches"; other books' history stays.

import Testing
import Foundation
@testable import Shpindle

@Suite("Search history is pruned when a book is deleted (task 0168)")
struct SearchHistoryPruneOnDeleteTests {

    @MainActor
    @Test func deletingABookRemovesItsSearchHistoryOnly() async throws {
        let persistence = try PersistenceTestHelper.makePersistence()
        let sha = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            + String(repeating: "0", count: 32)
        let doomed = try await PersistenceTestHelper.insertBook(persistence: persistence, sha: sha)
        let kept = try await PersistenceTestHelper.insertBook(
            persistence: persistence, sha: String(sha.reversed()), byteCount: 2048)

        let doomedHistory = SearchHistoryStore(bookKey: doomed)
        let keptHistory = SearchHistoryStore(bookKey: kept)
        defer { doomedHistory.clear(); keptHistory.clear() }
        doomedHistory.record("whale")
        keptHistory.record("harpoon")

        let viewModel = LibraryViewModel(persistence: persistence, preferenceStore: MockPreferenceStore())
        await viewModel.deleteBook(fingerprintKey: doomed)

        #expect(doomedHistory.entries().isEmpty)
        #expect(keptHistory.entries() == ["harpoon"])
    }
}
