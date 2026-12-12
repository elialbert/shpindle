// Purpose: Queries the device-library reconciler needs (task 0107, §21.5–§21.6):
// which server books this phone maps to a local book, and whether a book still
// has local changes the server has not acknowledged.
//
// Eviction never deletes rows: it only flips the Book's file state (see
// `setBookFileState`), so positions, highlights, notes, bookmarks, ink and their
// outbox entries all stay (§21.1).
//
// @coordinates-with: ShpindexDeviceLibrary.swift, PersistenceActor+FileState.swift

import Foundation
import SwiftData

/// A server book mapped to a local Book row.
struct ShpindexDeviceLibraryHolding: Sendable, Equatable {
    let bookID: String
    let fingerprintKey: String
    let format: String
    /// The server EPUB's sha256 the link was made with.
    let serverSHA256: String?
    /// The local file's sha256 (from its fingerprint).
    let localSHA256: String
    let fileIsLocal: Bool

    /// The local copy is the server's EPUB, so the server holds a copy of these bytes.
    var matchesServer: Bool {
        format == BookFormat.epub.rawValue && serverSHA256?.lowercased() == localSHA256.lowercased()
    }

    var fileURL: URL { ImportedBookFileURL.resolve(fingerprintKey: fingerprintKey, format: format) }

    /// Some file for this book is on the device, verified or not.
    var hasLocalFile: Bool { fileIsLocal && FileManager.default.fileExists(atPath: fileURL.path) }

    /// A complete, verified EPUB of the server book is on this device (§21.5 `present`).
    var isPresent: Bool {
        matchesServer && fileIsLocal && FileManager.default.fileExists(atPath: fileURL.path)
    }
}

extension PersistenceActor {
    /// Every non-purged server book linked to a local Book row, by server book id.
    func shpindexDeviceLibraryHoldings() throws -> [String: ShpindexDeviceLibraryHolding] {
        let context = ModelContext(modelContainer)
        let links = try context.fetch(FetchDescriptor<ShpindexSyncedBook>(predicate: #Predicate { !$0.purged }))
        var holdings: [String: ShpindexDeviceLibraryHolding] = [:]
        for link in links {
            guard let key = link.fingerprintKey else { continue }
            var descriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.fingerprintKey == key })
            descriptor.fetchLimit = 1
            guard let book = try context.fetch(descriptor).first else { continue }
            let id = link.bookId.lowercased()
            holdings[id] = ShpindexDeviceLibraryHolding(
                bookID: id, fingerprintKey: key, format: book.format,
                serverSHA256: link.fileSha256, localSHA256: book.fingerprint.contentSHA256,
                fileIsLocal: book.fileState == BookFileState.local.rawValue
            )
        }
        return holdings
    }

    /// Server book ids this local book is linked to.
    func shpindexBookIDs(fingerprintKey key: String) throws -> [String] {
        let context = ModelContext(modelContainer)
        let links = try context.fetch(FetchDescriptor<ShpindexSyncedBook>(
            predicate: #Predicate { $0.fingerprintKey == key && !$0.purged }
        ))
        return links.map { $0.bookId.lowercased() }
    }

    /// True while this book has a position, highlight, note, bookmark or ink change
    /// that is not yet acknowledged by the server (§21.6 step 6 `unsynced_data`).
    func shpindexBookHasUnsyncedData(bookID: String, fingerprintKey key: String) throws -> Bool {
        let context = ModelContext(modelContainer)
        let ink = FetchDescriptor<InkSyncOutboxEntry>(predicate: #Predicate { $0.bookFingerprintKey == key })
        if try context.fetchCount(ink) > 0 { return true }
        let annotations = FetchDescriptor<ShpindexAnnotationState>(predicate: #Predicate {
            $0.bookFingerprintKey == key && ($0.dirtyFields != "" || $0.pendingDelete || $0.inflightOpId != nil)
        })
        if try context.fetchCount(annotations) > 0 { return true }
        let id = bookID
        let position = FetchDescriptor<ShpindexPositionState>(predicate: #Predicate {
            $0.bookId == id && $0.pendingOpId != nil
        })
        return try context.fetchCount(position) > 0
    }
}
