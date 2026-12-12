// Purpose: PersistenceActor mutation for a book's file-presence state.
// Rows can be non-local when an older build restored them without their file;
// re-importing the file flips them back to `.local`.
//
// @coordinates-with: PersistenceActor.swift, Book.swift, BookFileState.swift,
//   BookImporter.swift

import Foundation
import SwiftData

extension PersistenceActor {

    /// Updates the file-presence state for a single book.
    func setBookFileState(fingerprintKey key: String, newState: BookFileState) async throws {
        let context = ModelContext(modelContainer)
        let predicate = #Predicate<Book> { $0.fingerprintKey == key }
        var descriptor = FetchDescriptor<Book>(predicate: predicate)
        descriptor.fetchLimit = 1
        guard let book = try context.fetch(descriptor).first else {
            throw PersistenceError.recordNotFound(key)
        }
        book.fileState = newState.rawValue
        try context.save()
    }
}
