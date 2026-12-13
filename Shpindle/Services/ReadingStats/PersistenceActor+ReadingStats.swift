// Purpose: Task 0180 — tells the reading-stats store which Shpindex book a local
// book is (by fingerprint key, else by file SHA-256, as positions do), whether
// that book was purged, and the reverse (a server book id's local book, for §9
// epoch recovery). Works for books deleted
// from the phone: a session on them still pushes by server id.
//
// @coordinates-with: ReadingStatsStore.swift, PersistenceActor+ShpindexPosition.swift

import Foundation
import SwiftData

extension PersistenceActor: ReadingStatsBookResolving {
    func readingStatsLink(fingerprintKey: String) async -> ReadingStatsBookLink {
        let context = ModelContext(modelContainer)
        let key = fingerprintKey
        let byKey = (try? context.fetch(FetchDescriptor<ShpindexSyncedBook>(
            predicate: #Predicate { $0.fingerprintKey == key }
        ))) ?? []
        var candidates = byKey
        if let sha = DocumentFingerprint(canonicalKey: key)?.contentSHA256, !sha.isEmpty {
            let bySha = (try? context.fetch(FetchDescriptor<ShpindexSyncedBook>(
                predicate: #Predicate { $0.fileSha256 == sha }
            ))) ?? []
            candidates += bySha
        }
        if let live = byKey.first(where: { !$0.purged }) ?? candidates.first(where: { !$0.purged }) {
            return .linked(bookId: live.bookId)
        }
        return candidates.isEmpty ? .unlinked : .purged
    }

    func readingStatsFingerprintKey(bookId: String) async -> String? {
        let context = ModelContext(modelContainer)
        let id = bookId
        let books = (try? context.fetch(FetchDescriptor<ShpindexSyncedBook>(
            predicate: #Predicate { $0.bookId == id }
        ))) ?? []
        guard let book = books.first else { return nil }
        if let key = book.fingerprintKey, !key.isEmpty { return key }
        return nil
    }
}
