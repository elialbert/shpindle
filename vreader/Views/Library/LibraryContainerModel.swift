import Foundation

/// Pure derivation layer for the re-skinned Library container.
struct LibraryContainerModel: Equatable, Sendable {

    /// Raw search text as typed into the search bar. Trimmed before use.
    let searchQuery: String


    /// Counts shown in the Library subtitle — `{total} books · {reading} reading`.
    struct SubtitleCounts: Equatable, Sendable {
        let total: Int
        let reading: Int
    }

    // MARK: - Derived state

    /// The query trimmed of surrounding whitespace, or `nil` when the
    /// trimmed query is empty (so a whitespace-only query is a no-op).
    var normalizedQuery: String? {
        let trimmed = searchQuery.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Show the Continue reading rail when the user is outside a search.
    var showsContinueReadingRail: Bool {
        normalizedQuery == nil
    }

    // MARK: - Filtering

    /// Books visible in the main grid or list for the active search query.
    func matchingBooks(in books: [LibraryBookItem]) -> [LibraryBookItem] {
        books.filter { book in
            matchesQuery(book)
        }
    }

    /// Books for the "Continue reading" rail — in-progress books that
    /// also satisfy the active search query.
    func continueReadingBooks(in books: [LibraryBookItem]) -> [LibraryBookItem] {
        books.filter { book in
            guard matchesQuery(book) else { return false }
            if case .inProgress = book.readingProgressState { return true }
            return false
        }
    }

    /// Subtitle counts over the WHOLE library — total books and the
    /// number currently in progress, independent of the search query.
    func subtitleCounts(for books: [LibraryBookItem]) -> SubtitleCounts {
        let reading = books.reduce(into: 0) { count, book in
            if case .inProgress = book.readingProgressState { count += 1 }
        }
        return SubtitleCounts(total: books.count, reading: reading)
    }

    // MARK: - Private

    /// Whether `book` matches the active search query. An empty /
    /// whitespace-only query matches everything. Otherwise the trimmed
    /// query must be a case-insensitive substring of the title or the
    /// author (a `nil` author simply never contributes a match).
    private func matchesQuery(_ book: LibraryBookItem) -> Bool {
        guard let query = normalizedQuery else { return true }
        if book.title.localizedCaseInsensitiveContains(query) {
            return true
        }
        if let author = book.author,
           author.localizedCaseInsensitiveContains(query) {
            return true
        }
        return false
    }
}
