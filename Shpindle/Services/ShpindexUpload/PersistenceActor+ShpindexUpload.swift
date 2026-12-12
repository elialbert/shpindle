// Purpose: Read-only queries the Shpindex uploader needs (task 0029): which local
// EPUBs have no server id yet. Linking reuses `linkShpindexLibraryBook` (0025).
//
// @coordinates-with: ShpindexBookUploader.swift, PersistenceActor+ShpindexLibrary.swift

import Foundation
import SwiftData

/// What the uploader needs to know about one local book before sending it.
struct ShpindexUploadCandidate: Equatable, Sendable {
    let title: String
    let source: ImportSource
}

extension PersistenceActor {
    /// Fingerprint keys of local EPUBs with no Shpindex link, oldest import first.
    /// Books downloaded from Shpindex are left out: the library client links those.
    func shpindexUploadBacklog() throws -> [String] {
        let context = ModelContext(modelContainer)
        let epub = BookFormat.epub.rawValue
        let local = BookFileState.local.rawValue
        var books = FetchDescriptor<Book>(predicate: #Predicate { $0.format == epub && $0.fileState == local })
        books.sortBy = [SortDescriptor(\.addedAt)]
        let linked = try linkedFingerprintKeys(context)
        return try context.fetch(books)
            .filter { !linked.contains($0.fingerprintKey) && $0.provenance.source != .shpindex }
            .map(\.fingerprintKey)
    }

    /// Fingerprint keys of every book linked to a server book, in no particular order.
    func shpindexLinkedFingerprintKeys() throws -> [String] {
        Array(try linkedFingerprintKeys(ModelContext(modelContainer)))
    }

    /// The book behind `fingerprintKey` if it still needs uploading; nil when it was
    /// deleted, is not a local EPUB, or is already linked to a server book.
    func shpindexUploadCandidate(_ fingerprintKey: String) throws -> ShpindexUploadCandidate? {
        let context = ModelContext(modelContainer)
        let key = fingerprintKey
        let descriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.fingerprintKey == key })
        guard let book = try context.fetch(descriptor).first,
              book.format == BookFormat.epub.rawValue,
              book.fileState == BookFileState.local.rawValue else { return nil }
        let linked = FetchDescriptor<ShpindexSyncedBook>(predicate: #Predicate { $0.fingerprintKey == key })
        guard try context.fetchCount(linked) == 0 else { return nil }
        return ShpindexUploadCandidate(title: book.title, source: book.provenance.source)
    }

    /// The account key the ink sync state (and so every server link) belongs to;
    /// nil when it belongs to no account.
    func shpindexLinkOwnerAccountKey() throws -> String? {
        var descriptor = FetchDescriptor<InkSyncState>()
        descriptor.fetchLimit = 1
        guard let key = try ModelContext(modelContainer).fetch(descriptor).first?.stateKey,
              key.hasPrefix("account:") else { return nil }
        return String(key.dropFirst("account:".count))
    }

    private func linkedFingerprintKeys(_ context: ModelContext) throws -> Set<String> {
        Set(try context.fetch(FetchDescriptor<ShpindexSyncedBook>()).compactMap(\.fingerprintKey))
    }
}
