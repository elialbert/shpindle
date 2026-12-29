// Purpose: Extension adding LibraryPersisting conformance to PersistenceActor.
// Provides library-specific queries: fetch all books, delete book.
// On delete, also removes the custom cover file (if any) via CustomCoverStore.
//
// @coordinates-with: PersistenceActor.swift, LibraryPersisting.swift, LibraryBookItem.swift,
//   CustomCoverStore.swift

import Foundation
import OSLog
import SwiftData

extension PersistenceActor: LibraryPersisting {

    /// Fetches all books for library display.
    func fetchAllLibraryBooks() async throws -> [LibraryBookItem] {
        let context = ModelContext(modelContainer)

        let bookDescriptor = FetchDescriptor<Book>()
        let books = try context.fetch(bookDescriptor)
        // Books whose local file is the server's EPUB: only these can drop the file safely (task 0125).
        var removable = Set<String>()
        for link in try context.fetch(FetchDescriptor<ShpindexSyncedBook>(predicate: #Predicate { !$0.purged && !$0.removed })) {
            if let key = link.fingerprintKey, let sha = link.fileSha256 { removable.insert(key + "|" + sha.lowercased()) }
        }

        return books.map { book in
            let canRemove = book.format == BookFormat.epub.rawValue
                && book.fileState == BookFileState.local.rawValue
                && removable.contains(book.fingerprintKey + "|" + book.fingerprint.contentSHA256.lowercased())
            return LibraryBookItem(
                fingerprintKey: book.fingerprintKey,
                title: book.title,
                author: book.author,
                coverImagePath: book.coverImagePath,
                format: book.format,
                fileByteCount: book.fileByteCount,
                addedAt: book.addedAt,
                lastOpenedAt: book.lastOpenedAt,
                isFavorite: book.isFavorite,
                lastReadAt: book.lastOpenedAt,
                fileState: BookFileState(rawValue: book.fileState) ?? .local,
                tags: book.tags,
                progressFraction: book.readingPosition?.locator.totalProgression,
                totalPageCount: book.totalPageCount,
                canRemoveDownload: canRemove
            )
        }
    }

    /// Deletes a book and all associated data.
    /// SwiftData cascade delete rules handle related entities
    /// (readingPosition, bookmarks, highlights, annotations).
    func deleteBook(fingerprintKey: String) async throws {
        let context = ModelContext(modelContainer)

        let bookPredicate = #Predicate<Book> { $0.fingerprintKey == fingerprintKey }
        var descriptor = FetchDescriptor<Book>(predicate: bookPredicate)
        descriptor.fetchLimit = 1

        var shpindexFile: URL?
        if let book = try context.fetch(descriptor).first {
            if book.format == BookFormat.epub.rawValue {
                let link = FetchDescriptor<ShpindexSyncedBook>(
                    predicate: #Predicate { $0.fingerprintKey == fingerprintKey }
                )
                if try book.provenance.source == .shpindex || context.fetchCount(link) > 0 {
                    shpindexFile = ImportedBookFileURL.resolve(fingerprintKey: fingerprintKey, format: book.format)
                }
            }
            context.delete(book)
        }

        // Remove custom cover file (if any). Non-fatal — don't block book deletion.
        try? CustomCoverStore.removeCover(for: fingerprintKey)
        OpenSnapshotStore.shared.remove(book: fingerprintKey)
        // Task 0168: the book's local "recent searches" go with it.
        SearchHistoryStore(bookKey: fingerprintKey).clear()

        try context.save()

        if let shpindexFile, FileManager.default.fileExists(atPath: shpindexFile.path) {
            do {
                try FileManager.default.removeItem(at: shpindexFile)
            } catch {
                TailLogger(subsystem: "com.elialbert.shpindle", category: "Library")
                    .error("Could not remove the local Shpindex EPUB")
            }
        }
    }
}
