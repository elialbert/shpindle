import Foundation
import SwiftData

extension PersistenceActor {
    // MARK: - Tag Operations

    /// Adds a tag to a book. Rejects empty tags. Deduplicates.
    func addTagToBook(bookFingerprintKey: String, tag: String) async throws {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw BookMetadataError.emptyName
        }

        let context = ModelContext(modelContainer)
        let key = bookFingerprintKey
        let predicate = #Predicate<Book> { $0.fingerprintKey == key }
        var descriptor = FetchDescriptor<Book>(predicate: predicate)
        descriptor.fetchLimit = 1

        guard let book = try context.fetch(descriptor).first else {
            throw BookMetadataError.bookNotFound(bookFingerprintKey)
        }

        if !book.tags.contains(trimmed) {
            book.tags.append(trimmed)
            try context.save()
        }
    }

    /// Removes a tag from a book.
    func removeTagFromBook(bookFingerprintKey: String, tag: String) async throws {
        let context = ModelContext(modelContainer)
        let key = bookFingerprintKey
        let predicate = #Predicate<Book> { $0.fingerprintKey == key }
        var descriptor = FetchDescriptor<Book>(predicate: predicate)
        descriptor.fetchLimit = 1

        guard let book = try context.fetch(descriptor).first else {
            throw BookMetadataError.bookNotFound(bookFingerprintKey)
        }

        book.tags.removeAll { $0 == tag }
        try context.save()
    }

    // MARK: - Aggregate Queries

    /// Fetches all unique tags across all books, sorted alphabetically.
    func fetchAllTags() async throws -> [String] {
        let context = ModelContext(modelContainer)
        let allBooks = try context.fetch(FetchDescriptor<Book>())
        var tagSet = Set<String>()
        for book in allBooks {
            for tag in book.tags {
                tagSet.insert(tag)
            }
        }
        return tagSet.sorted()
    }

    /// Fetches all unique series names across all books, sorted alphabetically.
    func fetchAllSeriesNames() async throws -> [String] {
        let context = ModelContext(modelContainer)
        let allBooks = try context.fetch(FetchDescriptor<Book>())
        var nameSet = Set<String>()
        for book in allBooks {
            if let name = book.seriesName, !name.isEmpty {
                nameSet.insert(name)
            }
        }
        return nameSet.sorted()
    }

    // MARK: - Series Operations

    /// Sets the series info for a book.
    func setBookSeries(
        bookFingerprintKey: String,
        seriesName: String?,
        seriesIndex: Int?
    ) async throws {
        let context = ModelContext(modelContainer)
        let key = bookFingerprintKey
        let predicate = #Predicate<Book> { $0.fingerprintKey == key }
        var descriptor = FetchDescriptor<Book>(predicate: predicate)
        descriptor.fetchLimit = 1

        guard let book = try context.fetch(descriptor).first else {
            throw BookMetadataError.bookNotFound(bookFingerprintKey)
        }

        book.seriesName = seriesName
        book.seriesIndex = seriesIndex
        try context.save()
    }

    /// Fetches books in a series, ordered by seriesIndex.
    /// Books with nil seriesIndex sort after those with an index.
    func fetchBooksInSeries(
        seriesName: String
    ) async throws -> [BookSeriesRecord] {
        let context = ModelContext(modelContainer)
        let descriptor = FetchDescriptor<Book>()
        let allBooks = try context.fetch(descriptor)

        let seriesBooks = allBooks
            .filter { $0.seriesName == seriesName }
            .sorted { lhs, rhs in
                switch (lhs.seriesIndex, rhs.seriesIndex) {
                case let (.some(l), .some(r)): return l < r
                case (.some, .none): return true
                case (.none, .some): return false
                case (.none, .none): return lhs.title < rhs.title
                }
            }

        return seriesBooks.map {
            BookSeriesRecord(
                fingerprintKey: $0.fingerprintKey,
                title: $0.title,
                seriesIndex: $0.seriesIndex
            )
        }
    }
}

enum BookMetadataError: Error, Equatable {
    case emptyName
    case bookNotFound(String)
}

struct BookSeriesRecord: Sendable, Equatable {
    let fingerprintKey: String
    let title: String
    let seriesIndex: Int?
}
