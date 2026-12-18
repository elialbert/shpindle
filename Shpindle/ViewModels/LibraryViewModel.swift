// Purpose: ViewModel for the library view. Manages book list, sorting,
// view mode, deletion, import wiring, and pull-to-refresh with throttling.
//
// Key decisions:
// - @Observable + @MainActor for SwiftUI integration.
// - Uses LibraryPersisting protocol for testability.
// - Uses BookImporting protocol for import testability.
// - Pull-to-refresh throttled to minimum 5s interval (configurable for tests).
// - Sort applied locally after fetch for responsiveness.
// - Books stored as [LibraryBookItem] (value types, not @Model).
// - Import processes all URLs, collects first error, reloads books after all imports.
//
// @coordinates-with: LibraryPersisting.swift, LibraryBookItem.swift, BookImporting.swift

import Foundation

/// View mode for the library display.
enum LibraryViewMode: String, Sendable {
    case grid
    case list
}

/// ViewModel for the library screen.
@Observable
@MainActor
final class LibraryViewModel {
    // MARK: - Published State

    /// Current list of books, sorted by current sort order.
    private(set) var books: [LibraryBookItem] = []

    /// Current view mode (grid or list). Persisted via PreferenceStore. (bug #75)
    var viewMode: LibraryViewMode = .grid {
        didSet {
            if oldValue != viewMode {
                preferenceStore?.set(viewMode.rawValue, forKey: Self.viewModeKey)
            }
        }
    }

    /// Current sort order. Changing triggers re-sort and persists. (bug #75)
    var sortOrder: LibrarySortOrder = .title {
        didSet {
            if oldValue != sortOrder {
                books = Self.sorted(unsortedBooks, by: sortOrder)
                preferenceStore?.set(sortOrder.rawValue, forKey: Self.sortOrderKey)
            }
        }
    }

    /// Whether the initial load has not yet completed.
    /// True until the first `loadBooks()` call finishes (success or failure).
    private(set) var isInitialLoad = true

    /// Whether a refresh is in progress.
    private(set) var isRefreshing = false

    /// Error message from the last failed operation, if any.
    private(set) var errorMessage: String?

    /// Success notice from the last import (a Kindle file sent to Shpindex).
    private(set) var noticeMessage: String?

    /// Sends a Kindle file to Shpindex and returns the notice to show. Nil
    /// leaves the file to the importer, which refuses it.
    @ObservationIgnored var importKindle: ((URL) async throws -> String)?

    /// Whether the library is empty.
    var isEmpty: Bool { books.isEmpty }

    // MARK: - Private

    /// Unsorted backing store for re-sorting without re-fetch.
    private var unsortedBooks: [LibraryBookItem] = []

    /// Persistence layer (injected for testability).
    private let persistence: any LibraryPersisting

    /// Book importer (injected for testability). Nil means import is a no-op.
    private let importer: (any BookImporting)?

    /// Preference store for persisting sort order and view mode. (bug #75)
    private let preferenceStore: (any PreferenceStoring)?

    /// Minimum interval between refreshes.
    private let throttleInterval: TimeInterval

    /// Timestamp of last successful refresh. Only updated on success
    /// so that failed refreshes don't block retry.
    private var lastRefreshTime: Date?

    /// Bug #197: when a `refresh()` call arrives while another is in flight,
    /// we set this flag and run one trailing refresh after the current one
    /// finishes — so a burst of `.bookDidImport` notifications from a
    /// multi-import (several books inserted in quick
    /// succession) doesn't leave the library stale because the second
    /// notification arrived during the first refresh's DB fetch and got
    /// dropped. Only the trailing edge is coalesced; intermediate calls
    /// don't queue up.
    private var hasPendingRefresh = false

    /// Runs before a book is deleted, while its Shpindex link still exists (§21.2 manual evict).
    var willDeleteBook: (@MainActor (String) async -> Void)?

    /// Downloads a not-downloaded book from the Shpindex server through the same path as the
    /// Shpindex sheet (task 0128). Nil means no server is wired.
    var downloadBookHandler: (@MainActor (String) async -> BookDownloadOutcome)?

    /// Books whose tap-started download is running; the cell shows progress and a second tap
    /// does not start another download.
    private(set) var downloadingKeys: Set<String> = []

    /// The one book that opens itself when its download finishes: the last one tapped, and only
    /// while the library is still showing.
    private var pendingOpenKey: String?

    /// Short, non-blocking message (a toast); the view clears it after a moment.
    private(set) var transientMessage: String?

    /// Drops a downloaded book's file and keeps its data (task 0125); says why when it could not.
    var removeDownloadHandler: (@MainActor (String) async -> RemoveDownloadOutcome)?

    // MARK: - Init

    // Persistence keys for UserDefaults (bug #75)
    static let sortOrderKey = "library.sortOrder"
    static let viewModeKey = "library.viewMode"

    init(
        persistence: any LibraryPersisting,
        importer: (any BookImporting)? = nil,
        preferenceStore: (any PreferenceStoring)? = nil,
        throttleInterval: TimeInterval = 5.0
    ) {
        self.persistence = persistence
        self.importer = importer
        self.preferenceStore = preferenceStore
        self.throttleInterval = throttleInterval

        // Restore persisted preferences (bug #75)
        reloadPersistedPreferences()
    }

    /// Reads sort order and view mode; again after synced settings were applied (task 0111).
    func reloadPersistedPreferences() {
        if let store = preferenceStore {
            if let raw = store.string(forKey: Self.sortOrderKey),
               let order = LibrarySortOrder(rawValue: raw) {
                self.sortOrder = order
            }
            if let raw = store.string(forKey: Self.viewModeKey),
               let mode = LibraryViewMode(rawValue: raw) {
                self.viewMode = mode
            }
        }
    }

    // MARK: - Actions

    /// Loads all books from persistence and applies current sort order.
    func loadBooks() async {
        do {
            let fetched = try await persistence.fetchAllLibraryBooks()
            unsortedBooks = fetched
            books = Self.sorted(fetched, by: sortOrder)
            errorMessage = nil
        } catch {
            errorMessage = error is CancellationError
                ? nil
                : ErrorMessageAuditor.sanitize(error)
        }
        isInitialLoad = false
    }

    /// Refreshes the book list, throttled to prevent rapid consecutive calls.
    /// Re-entrant calls (while already refreshing) are coalesced into one
    /// trailing refresh — see `hasPendingRefresh` above for the rationale.
    /// - Parameter force: If true, bypasses the throttle (e.g., after navigation back from reader).
    func refresh(force: Bool = false) async {
        // Re-entrancy: mark a trailing refresh and bail; the in-flight call
        // will pick it up after it finishes (bug #197 coalescing).
        if isRefreshing {
            hasPendingRefresh = true
            return
        }

        // Throttle check (skip when force is true)
        if !force, let last = lastRefreshTime,
           Date().timeIntervalSince(last) < throttleInterval {
            return
        }

        isRefreshing = true
        defer { isRefreshing = false }

        // Drain pending work until quiescent. Each iteration clears
        // `hasPendingRefresh` BEFORE the fetch so any refresh that arrives
        // DURING the fetch flips the flag back on, ensuring it isn't lost.
        // Safety bound (8 iterations) defends against a runaway loop if
        // an external poster ever fires faster than the fetch can drain;
        // in practice 1–2 iterations is the normal case.
        var iterations = 0
        repeat {
            hasPendingRefresh = false
            await loadBooks()
            if errorMessage == nil {
                lastRefreshTime = Date()
            }
            iterations += 1
        } while hasPendingRefresh && iterations < 8

        // If the safety bound tripped while pending work was still queued,
        // don't abandon it — dispatch a follow-up Task that re-enters
        // `refresh(force:)` after `isRefreshing` has been cleared by the
        // `defer`. This preserves the invariant "every observed pending
        // refresh runs at least one fetch after it was observed" even
        // under sustained notification bursts that exceed the loop bound.
        if hasPendingRefresh {
            hasPendingRefresh = false
            Task { @MainActor [weak self] in
                await self?.refresh(force: true)
            }
        }
    }

    /// Deletes a book by fingerprint key.
    func deleteBook(fingerprintKey: String) async {
        await willDeleteBook?(fingerprintKey)
        do {
            try await persistence.deleteBook(fingerprintKey: fingerprintKey)
            unsortedBooks.removeAll { $0.fingerprintKey == fingerprintKey }
            books.removeAll { $0.fingerprintKey == fingerprintKey }
            errorMessage = nil
        } catch {
            errorMessage = ErrorMessageAuditor.sanitize(error)
        }
    }

    /// "Remove download": the file goes, the Book row and reading data stay.
    func removeDownload(fingerprintKey: String) async {
        guard let removeDownloadHandler else { return }
        let outcome = await removeDownloadHandler(fingerprintKey)
        if outcome == .removed {
            errorMessage = nil
            await refresh(force: true)
        } else {
            errorMessage = Self.removeDownloadMessage(outcome)
        }
    }

    static func removeDownloadMessage(_ outcome: RemoveDownloadOutcome) -> String {
        switch outcome {
        case .unsyncedChanges:
            "This book has reading changes that haven't synced yet. Try again once you're online."
        case .bookOpen:
            "Couldn't remove the download. Close the book and try again."
        case .removed, .failed:
            "Couldn't remove the download. Try again in a moment."
        }
    }

    // MARK: - Tap to download (task 0128)

    static let downloadFailedMessage = "Couldn't download — check your connection"
    static let notLinkedMessage = "This book isn't available from your Shpindex library right now, so it can't be downloaded."

    /// A tap on a book. A readable book opens at once. A not-downloaded book downloads, then
    /// opens unless the user tapped another book or left the library meanwhile.
    func tapBook(_ book: LibraryBookItem, open: @MainActor (LibraryBookItem) -> Void) async {
        // The importer marks the file `.local` and posts `.bookDidImport` before the download is
        // verified and linked, so the row can look readable while the download still runs (and
        // may roll back). A tap then waits for that download instead of opening early.
        if downloadingKeys.contains(book.fingerprintKey) {
            pendingOpenKey = book.fingerprintKey
            return
        }
        if book.isReadable {
            pendingOpenKey = nil
            open(book)
            return
        }
        let key = book.fingerprintKey
        pendingOpenKey = key
        guard downloadingKeys.insert(key).inserted else { return }
        defer { downloadingKeys.remove(key) }
        guard let downloadBookHandler else {
            if pendingOpenKey == key { pendingOpenKey = nil }
            transientMessage = Self.notLinkedMessage
            return
        }
        let outcome = await downloadBookHandler(key)
        switch outcome {
        case .downloaded:
            // Not `refresh(force:)`: it returns at once when a refresh is already running, which
            // could leave the stale `.remoteOnly` row here. Wait for a fetch that has finished.
            await loadBooks()
            if pendingOpenKey == key, let fresh = books.first(where: { $0.fingerprintKey == key }), fresh.isReadable {
                pendingOpenKey = nil
                open(fresh)
            }
        case .failed:
            if pendingOpenKey == key { pendingOpenKey = nil }
            transientMessage = Self.downloadFailedMessage
        case .notLinked:
            if pendingOpenKey == key { pendingOpenKey = nil }
            transientMessage = Self.notLinkedMessage
        }
    }

    /// The user left the library (a reader or a sheet opened): a finishing download stays quiet.
    func cancelPendingOpen() { pendingOpenKey = nil }

    func clearTransientMessage() { transientMessage = nil }

    /// Imports files from the given URLs via the BookImporter pipeline.
    /// Processes all URLs sequentially, collecting the first error encountered.
    /// Reloads the book list after all imports complete.
    func importFiles(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        guard let importer else {
            // No importer configured — nothing to do.
            // This is expected only in tests using ViewModel without import wiring.
            return
        }

        var firstError: (any Error)?
        var notice: String?

        for url in urls {
            do {
                if let importKindle, BookFormat.isKindleExtension(url.pathExtension) {
                    notice = try await importKindle(url)
                } else {
                    _ = try await importer.importFile(at: url, source: .filesApp)
                }
            } catch is CancellationError {
                // Don't surface cancellation as user-facing error
                continue
            } catch {
                if firstError == nil {
                    firstError = error
                }
            }
        }

        await loadBooks()

        if let error = firstError {
            // One alert at a time: a failure also reports any file that was sent.
            errorMessage = [ErrorMessageAuditor.sanitize(error), notice].compactMap { $0 }.joined(separator: "\n\n")
        } else {
            noticeMessage = notice
        }
    }

    func clearNotice() {
        noticeMessage = nil
    }

    /// Toggles between grid and list view modes.
    func toggleViewMode() {
        viewMode = viewMode == .grid ? .list : .grid
    }

    /// Updates the in-memory lastReadAt for a book that was just closed,
    /// bypassing SwiftData ModelContext isolation (bug #45 v4).
    /// Does NOT call loadBooks() — that re-fetches from DB and overwrites
    /// the in-memory fix with stale data before recomputeStats() commits.
    func markBookAsJustRead(fingerprintKey: String) {
        let now = Date()
        // Update in-memory backing store directly
        if let idx = unsortedBooks.firstIndex(where: { $0.fingerprintKey == fingerprintKey }) {
            unsortedBooks[idx].lastReadAt = now
        }
        // Re-sort immediately with updated data
        books = Self.sorted(unsortedBooks, by: sortOrder)
        // The close saved the position before posting, so the stored progress is current:
        // patch just this book's progress (task 0234), keeping the in-memory lastReadAt.
        Task { @MainActor [weak self] in await self?.refreshProgress(fingerprintKey: fingerprintKey) }
    }

    /// Re-reads one book's reading progress from persistence into the list without touching its
    /// other fields. A fetch that lands after the book is gone changes nothing.
    func refreshProgress(fingerprintKey: String) async {
        guard let fetched = try? await persistence.fetchAllLibraryBooks(),
              let fresh = fetched.first(where: { $0.fingerprintKey == fingerprintKey }) else { return }
        guard let idx = unsortedBooks.firstIndex(where: { $0.fingerprintKey == fingerprintKey }),
              unsortedBooks[idx].progressFraction != fresh.progressFraction else { return }
        unsortedBooks[idx].progressFraction = fresh.progressFraction
        books = Self.sorted(unsortedBooks, by: sortOrder)
    }

    /// Clears the current error message.
    func clearError() {
        errorMessage = nil
    }

    /// The alert text for a shared or opened file Shpindle can't read (task 0234).
    static func unsupportedFileMessage(extension ext: String) -> String {
        let what = ext.isEmpty ? "That file type isn't" : "\".\(ext.prefix(12))\" files aren't"
        return "\(what) supported. Shpindle reads EPUB and PDF books, and sends Kindle files to Shpindex."
    }

    /// Sets an error message from external callers (e.g., file importer failures).
    func setError(_ message: String) {
        errorMessage = message
    }

    // MARK: - Sorting

    /// Sorts books by the given sort order.
    private static func sorted(
        _ books: [LibraryBookItem],
        by order: LibrarySortOrder
    ) -> [LibraryBookItem] {
        switch order {
        case .title:
            return books.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .addedAt:
            return books.sorted { $0.addedAt > $1.addedAt }
        case .lastReadAt:
            return books.sorted { lhs, rhs in
                switch (lhs.lastReadAt, rhs.lastReadAt) {
                case let (l?, r?): return l > r
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return false
                }
            }
        }
    }
}


/// How a tap-started download of a not-downloaded book ended.
enum BookDownloadOutcome: Equatable, Sendable {
    case downloaded
    /// Offline, server error, or a bad file; the book stays not downloaded.
    case failed
    /// The book has no usable server link.
    case notLinked
}
