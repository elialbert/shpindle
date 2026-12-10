import Foundation
import SwiftData

extension PersistenceActor {
    func linkShpindexLibraryBook(
        _ book: ShpindexLibraryBook, fingerprint: DocumentFingerprint, accountKey: String,
        fileSHA256: String? = nil
    ) throws {
        try Task.checkCancellation()
        let context = ModelContext(modelContainer)
        let ownerKey = "account:\(accountKey)"
        let owner = FetchDescriptor<InkSyncState>(predicate: #Predicate { $0.stateKey == ownerKey })
        guard try context.fetchCount(owner) > 0 else {
            throw ShpindexLibraryError.notSignedIn
        }
        let key = fingerprint.canonicalKey
        let local = FetchDescriptor<Book>(predicate: #Predicate { $0.fingerprintKey == key })
        guard try context.fetchCount(local) > 0 else { throw ShpindexLibraryError.importFailed }

        let id = book.bookID
        let linked = FetchDescriptor<ShpindexSyncedBook>(predicate: #Predicate { $0.bookId == id })
        if let existing = try context.fetch(linked).first {
            // A sync delta may already have applied a newer removal or tombstone.
            guard !existing.purged else { throw ShpindexLibraryError.invalidBook }
            existing.fingerprintKey = key
            existing.fileSha256 = fileSHA256 ?? fingerprint.contentSHA256
            if book.rev >= existing.rev {
                existing.rev = book.rev
                existing.removed = false
            }
        } else {
            context.insert(ShpindexSyncedBook(
                bookId: id, fingerprintKey: key, fileSha256: fileSHA256 ?? fingerprint.contentSHA256,
                rev: book.rev, removed: false, purged: false
            ))
        }
        // Task 92: open a downloaded book at its synced position.
        try adoptStoredPosition(bookId: id, in: context)
        // Task 0095: create pulled highlights, notes and bookmarks for the downloaded book.
        let annotationsChanged = try materializePendingAnnotations(in: context)
        try context.save()
        if annotationsChanged { postPulledAnnotationChanges() }
    }
}
