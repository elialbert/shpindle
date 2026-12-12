// Purpose: DEBUG-only seed that puts the first two seeded books "in progress"
// (task 0104). With `--seed-books --seed-in-progress`, the library shows the
// Continue Reading rail, so UI tests can check the rail against the sort header.
//
// @coordinates-with: ShpindleApp.swift, TestSeeder.swift, LibraryContainerModel.swift

#if DEBUG

import Foundation
import SwiftData

extension TestSeeder {
    static let inProgressArgument = "--seed-in-progress"

    static func seedInProgress(persistence: PersistenceActor) async {
        do {
            try await persistence.debugSeedInProgress()
        } catch {
            AppLogger.general.warning("failed to seed in-progress books: \(error)")
        }
    }
}

extension PersistenceActor {
    /// Gives the first two books (by title) a 40% reading position.
    func debugSeedInProgress() throws {
        let context = ModelContext(modelContainer)
        let books = try context.fetch(FetchDescriptor<Book>(sortBy: [SortDescriptor(\.title)]))
        for book in books.prefix(2) where book.readingPosition == nil {
            let locator = Locator(
                bookFingerprint: book.fingerprint, href: nil, progression: nil,
                totalProgression: 0.4, cfi: nil, page: nil, charOffsetUTF16: nil,
                charRangeStartUTF16: nil, charRangeEndUTF16: nil,
                textQuote: nil, textContextBefore: nil, textContextAfter: nil
            )
            let position = ReadingPosition(locator: locator, updatedAt: Date(), deviceId: "debug")
            position.book = book
            book.readingPosition = position
            context.insert(position)
        }
        try context.save()
    }
}

#endif
