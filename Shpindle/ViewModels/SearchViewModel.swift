// Purpose: ViewModel for full-text search with debounced query and pagination.
//
// Key decisions:
// - @Observable + @MainActor for SwiftUI integration.
// - 300ms debounce on query changes to avoid excessive FTS5 queries.
// - Cancels previous search on new query input.
// - Empty query immediately clears results.
// - Pagination via loadMore() for infinite scroll.
// - Uses protocol SearchProviding for testability.
//
// @coordinates-with SearchService.swift, SearchView.swift

import Foundation

/// ViewModel for the search interface.
@Observable
@MainActor
final class SearchViewModel {

    // MARK: - Published State

    /// Current search query text.
    var query: String = "" {
        didSet {
            if oldValue != query {
                onQueryChanged()
            }
        }
    }

    /// Current page of search results.
    private(set) var results: [SearchResult] = []

    /// Whether a search is in progress.
    private(set) var isSearching = false

    /// Whether more results are available.
    private(set) var hasMore = false

    /// Error message from the last failed search, if any.
    var errorMessage: String?

    /// Whether no results were found for a non-empty query.
    var noResultsFound: Bool {
        !query.isEmpty && results.isEmpty && !isSearching && !isIndexing
            && errorMessage == nil && hasSearched
    }

    /// Whether the book's search index is still being built. While true,
    /// searches are held back (they would find "nothing" in a half-built
    /// index) and the sheet shows "Indexing book…". Set by
    /// `ReaderSearchCoordinator`; clearing it re-runs the current query.
    private(set) var isIndexing = false

    /// Marks the index build started/finished. When it finishes, the current
    /// query (if any) runs without the user retyping.
    func setIndexing(_ indexing: Bool) {
        guard isIndexing != indexing else { return }
        isIndexing = indexing
        if !indexing { retriggerIfNeeded() }
    }

    // MARK: - Private

    private let searchService: any SearchProviding
    private let bookFingerprint: DocumentFingerprint
    private let pageSize: Int
    private let debounceInterval: Duration
    private let sleep: DebounceSleep
    private let history: SearchHistoryStore

    private var currentPage = 0
    private var searchTask: Task<Void, Never>?
    private var hasSearched = false

    // MARK: - Init

    init(
        searchService: any SearchProviding,
        bookFingerprint: DocumentFingerprint,
        pageSize: Int = 20,
        debounceInterval: Duration = .milliseconds(300),
        historyDefaults: UserDefaults = .standard,
        sleep: @escaping DebounceSleep = DebounceSleeper.system
    ) {
        self.searchService = searchService
        self.bookFingerprint = bookFingerprint
        self.pageSize = pageSize
        self.debounceInterval = debounceInterval
        self.sleep = sleep
        self.history = SearchHistoryStore(
            defaults: historyDefaults, bookKey: bookFingerprint.canonicalKey
        )
        self.recentSearches = history.entries()
    }

    // MARK: - Recent searches

    /// Recent queries for this book, newest first. Shown while the field is empty.
    private(set) var recentSearches: [String]

    /// The (trimmed) query that produced the currently displayed `results`.
    /// Differs from `query` during the typing debounce.
    private(set) var resultsQuery: String?

    /// Records the field text (keyboard submit).
    func recordCurrentQuery() {
        history.record(query)
        recentSearches = history.entries()
    }

    /// Records the query that produced the displayed results (a result was opened).
    func recordResultsQuery() {
        guard let resultsQuery else { return }
        history.record(resultsQuery)
        recentSearches = history.entries()
    }

    /// Tap on a history row: fill the field and run it like a submit.
    func useRecentSearch(_ text: String) {
        query = text
        history.record(text)
        recentSearches = history.entries()
        // Run now rather than waiting out the typing debounce.
        retriggerIfNeeded()
    }

    func removeRecentSearch(_ text: String) {
        history.remove(text)
        recentSearches = history.entries()
    }

    func clearRecentSearches() {
        history.clear()
        recentSearches = []
    }

    // MARK: - Actions

    /// Loads the next page of results.
    func loadMore() async {
        guard hasMore, !isSearching else { return }
        let previousPage = currentPage
        currentPage += 1
        await performSearch(appendResults: true)
        // Rollback page on failure so retry doesn't skip results
        if errorMessage != nil {
            currentPage = previousPage
        }
    }

    /// Clears the current error message.
    func clearError() {
        errorMessage = nil
    }

    /// Re-triggers the current search if the user already has a query.
    /// Called after the search index finishes building so results appear
    /// without the user needing to retype.
    func retriggerIfNeeded() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchTask?.cancel()
        searchTask = Task { await resetAndSearch() }
    }

    // MARK: - Private

    private func onQueryChanged() {
        // Cancel any pending search
        searchTask?.cancel()

        // Clear any temporary search highlight in the reader bridge
        NotificationCenter.default.post(name: .searchHighlightClear, object: nil)

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            results = []
            resultsQuery = nil
            hasMore = false
            currentPage = 0
            isSearching = false
            errorMessage = nil
            hasSearched = false
            return
        }

        // A new, different query: until its results land, "No results" for
        // the previous query would be wrong.
        hasSearched = false

        // Debounced search
        searchTask = Task { [weak self, debounceInterval, sleep] in
            do {
                try await sleep(debounceInterval)
            } catch {
                return // Cancelled
            }
            await self?.resetAndSearch()
        }
    }

    private func resetAndSearch() async {
        // Keep the previous results on screen until this search replaces them
        // (a stale search that returns early must not leave an empty list).
        currentPage = 0
        await performSearch(appendResults: false)
    }

    private func performSearch(appendResults: Bool) async {
        let currentQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !currentQuery.isEmpty else { return }
        // Index still building: hold the search; `setIndexing(false)` re-runs it.
        guard !isIndexing else { return }

        isSearching = true
        errorMessage = nil
        defer { isSearching = false }

        do {
            let page = try await searchService.search(
                query: currentQuery,
                bookFingerprint: bookFingerprint,
                page: currentPage,
                pageSize: pageSize
            )

            // Check if query changed while we were searching
            guard query.trimmingCharacters(in: .whitespacesAndNewlines) == currentQuery else {
                return
            }

            if appendResults {
                results.append(contentsOf: page.results)
            } else {
                results = page.results
            }
            resultsQuery = currentQuery
            hasMore = page.hasMore
            hasSearched = true
        } catch {
            if !(error is CancellationError) {
                errorMessage = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            }
        }
    }
}
