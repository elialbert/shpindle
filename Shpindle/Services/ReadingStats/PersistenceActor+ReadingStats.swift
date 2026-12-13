// Purpose: Task 0180 — tells the reading-stats store which Shpindex book a local
// book is (by fingerprint key, else by file SHA-256, as positions do), whether
// that book was purged, and the reverse (a server book id's local book, for §9
// epoch recovery). The links come with the sync state's account, tenant and
// epoch from the same read, so the store can tag each write with where it
// happened. Works for books deleted from the phone: a session on them still
// pushes by server id.
//
// @coordinates-with: ReadingStatsStore.swift, PersistenceActor+ShpindexPosition.swift

import Foundation
import SwiftData

extension PersistenceActor: ReadingStatsBookResolving {
    /// One read (this actor runs it whole): the sync state's owner, tenant and
    /// epoch agree with the links, even while a §9 resync commits.
    func readingStatsContext(fingerprintKeys: Set<String>) async -> ReadingStatsContext {
        let context = ModelContext(modelContainer)
        var result = ReadingStatsContext()
        var descriptor = FetchDescriptor<InkSyncState>()
        descriptor.fetchLimit = 1
        if let state = try? context.fetch(descriptor).first {
            let prefix = "account:"
            if state.stateKey.hasPrefix(prefix) { result.account = String(state.stateKey.dropFirst(prefix.count)) }
            result.tenant = state.tenantId.flatMap { $0.isEmpty ? nil : $0 }
            result.epoch = state.syncEpoch.flatMap { $0.isEmpty ? nil : $0 }
        }
        for key in fingerprintKeys { result.links[key] = link(fingerprintKey: key, in: context) }
        return result
    }

    private func link(fingerprintKey key: String, in context: ModelContext) -> ReadingStatsBookLink {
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
