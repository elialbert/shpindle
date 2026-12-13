// Purpose: Task 0182 — the reader's top-right bookmark button. Owns the open
// book's bookmarks and whether the page on screen carries one (the filled
// icon), and toggles a bookmark there.
//
// Key decisions:
// - Format-agnostic. The format host attaches a `ReaderBookmarkPage`: the
//   locator to save for the page on screen, and which bookmarks are on it.
//   EPUB answers from the text on the page (a bookmark keeps its place through
//   a reflow), PDF from the page index.
// - "On this page" is asked of the host, never matched by locator hash: a
//   bookmark saved before a font change, or pulled from another device, has a
//   different locator from the page's current one.
// - Tapping a filled icon removes every bookmark on the page on screen.
// - Two independent guards. `pageEpoch` (refresh, toggle, page change,
//   detach): a late visibility answer is dropped, so it can never undo a tap
//   or show the previous page's state. `listEpoch` (reload, toggle): a stale
//   store read is dropped. A page turn never cancels a pending list reload.
// - A store failure is never reported as done: only bookmarks actually
//   removed leave the list, and `failureMessage` tells the reader.
// - The list and the icon reload on
//   `.readerAnnotationsDidChange` (local edits and sync pulls), observed with
//   `addMainActorObserver` because the store posts it off the main thread.
//
// @coordinates-with: ReaderContainerView.swift, ReaderTopChrome.swift,
//   ReadiumEPUBHost+Bookmarks.swift, PDFReaderContainerView.swift,
//   PersistenceActor+Bookmarks.swift, TOCSheet.swift

import Foundation

/// What a format host tells the bookmark button about the page on screen.
struct ReaderBookmarkPage {
    /// The locator to save for the page on screen; nil while it is not known.
    let currentTarget: @MainActor () async -> Locator?
    /// The ids of `bookmarks` that are on the page or spread on screen.
    let visibleIds: @MainActor (_ bookmarks: [BookmarkRecord]) async -> Set<UUID>
}

@Observable
@MainActor
final class ReaderBookmarkController {
    /// The filled icon: the page on screen carries a bookmark.
    private(set) var isPageBookmarked = false
    /// The book's bookmarks (store order; the Bookmarks tab sorts them).
    private(set) var bookmarks: [BookmarkRecord] = []
    /// Titles new bookmarks (chapter, else page label). Set by the container.
    @ObservationIgnored var titleForLocator: @MainActor (Locator) -> String? = { _ in nil }
    /// Set when a tap could not save or remove; the container shows it.
    var failureMessage: String?

    @ObservationIgnored private let bookKey: String
    @ObservationIgnored private let store: any BookmarkPersisting
    @ObservationIgnored private var page: ReaderBookmarkPage?
    @ObservationIgnored private var pageToken: UUID?
    @ObservationIgnored private var pageEpoch = 0
    @ObservationIgnored private var listEpoch = 0
    @ObservationIgnored private var isToggling = false
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private let center: NotificationCenter

    init(bookKey: String, store: any BookmarkPersisting, center: NotificationCenter = .default) {
        self.bookKey = bookKey
        self.store = store
        self.center = center
    }

    /// The reader went away: no more reloads until `resume`.
    func stop() {
        refreshTask?.cancel()
        reloadTask?.cancel()
        pageEpoch += 1
        listEpoch += 1
        if let observer { center.removeObserver(observer) }
        observer = nil
    }

    /// The reader is back (it can disappear and reappear without being rebuilt):
    /// listen again and catch up on anything that changed meanwhile.
    func resume() {
        guard observer == nil, page != nil else { return }
        observeChanges()
        scheduleReload()
    }

    private func observeChanges() {
        guard observer == nil else { return }
        observer = center.addMainActorObserver(forName: .readerAnnotationsDidChange) { [weak self] in
            self?.scheduleReload()
        }
    }

    // MARK: - Host attachment

    /// The host's page is ready. Returns a token for `detach`.
    @discardableResult
    func attach(_ page: ReaderBookmarkPage) -> UUID {
        let token = UUID()
        self.page = page
        pageToken = token
        observeChanges()
        scheduleReload()
        return token
    }

    /// The host went away. A stale token (a newer host attached) is ignored.
    func detach(_ token: UUID) {
        guard pageToken == token else { return }
        page = nil
        pageToken = nil
        pageEpoch += 1
        refreshTask?.cancel()
        isPageBookmarked = false
    }

    // MARK: - Updates

    /// The page on screen changed (turn, jump, relayout).
    func pageDidChange() {
        scheduleRefresh()
    }

    private func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in await self?.refresh() }
    }

    private func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in await self?.reload() }
    }

    /// Reloads the list, then the icon. Independent of page refreshes: a page
    /// turn while the store read is out does not drop the new list.
    func reload() async {
        listEpoch += 1
        let started = listEpoch
        guard let loaded = try? await store.fetchBookmarks(forBookWithKey: bookKey),
              listEpoch == started, !Task.isCancelled else { return }
        bookmarks = loaded
        scheduleRefresh()
    }

    /// Asks the host which bookmarks are on the page on screen.
    func refresh() async {
        pageEpoch += 1
        let started = pageEpoch
        guard let page else {
            isPageBookmarked = false
            return
        }
        let visible = bookmarks.isEmpty ? [] : await page.visibleIds(bookmarks)
        guard pageEpoch == started, !Task.isCancelled else { return }
        isPageBookmarked = !visible.isEmpty
    }

    // MARK: - Toggle

    /// The button: remove the bookmarks on the page on screen, or add one there.
    /// Returns what it did (nil: nothing, e.g. the page is not ready or a
    /// toggle is already running; `.failed`: the store refused, see
    /// `failureMessage`).
    @discardableResult
    func toggle() async -> ToggleResult? {
        guard !isToggling, let page else { return nil }
        isToggling = true
        defer { isToggling = false }
        refreshTask?.cancel()
        pageEpoch += 1
        let started = pageEpoch
        // This tap's read is the newest list; an older reload must not land after it.
        reloadTask?.cancel()
        listEpoch += 1

        // Read the store, not the last load: a tap can come before the first
        // load (or a sync pull's reload) has landed.
        if let loaded = try? await store.fetchBookmarks(forBookWithKey: bookKey) {
            bookmarks = loaded
        }
        let visible = bookmarks.isEmpty ? [] : await page.visibleIds(bookmarks)
        let result: ToggleResult
        if !visible.isEmpty {
            var removed = Set<UUID>()
            for id in visible {
                do {
                    try await store.removeBookmark(bookmarkId: id)
                    removed.insert(id)
                } catch {
                    AppLogger.reader.error("bookmark remove failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            bookmarks.removeAll { removed.contains($0.bookmarkId) }
            result = removed.count == visible.count ? .removed : .failed
        } else {
            guard let locator = await page.currentTarget() else { return nil }
            do {
                let record = try await store.addBookmark(
                    locator: locator, title: titleForLocator(locator), toBookWithKey: bookKey)
                if !bookmarks.contains(where: { $0.bookmarkId == record.bookmarkId }) {
                    bookmarks.append(record)
                }
                result = .added
            } catch {
                AppLogger.reader.error("bookmark add failed: \(error.localizedDescription, privacy: .public)")
                result = .failed
            }
        }
        switch result {
        case .failed:
            failureMessage = visible.isEmpty
                ? "The bookmark could not be saved." : "The bookmark could not be removed."
            // The icon shows what the store holds now.
            scheduleRefresh()
        case .added, .removed:
            // Moved on while saving: the icon is the new page's, so ask again.
            if pageEpoch == started, self.page != nil {
                isPageBookmarked = result == .added
            } else {
                scheduleRefresh()
            }
        }
        return result
    }

    enum ToggleResult: Equatable { case added, removed, failed }

    #if DEBUG
    /// Waits for the scheduled reload/refresh (tests).
    func settledForTesting() async {
        while true {
            let reload = reloadTask, refresh = refreshTask
            await reload?.value
            await refresh?.value
            if reloadTask == reload, refreshTask == refresh { return }
        }
    }
    #endif

    // MARK: - Order

    /// Sorts bookmarks by position in the book: PDF page; EPUB spine index,
    /// then progression in the chapter (a reflow keeps that order), with the
    /// whole-book progression for a chapter the spine does not list. Ties keep
    /// creation order.
    nonisolated static func sorted(_ records: [BookmarkRecord], spineHrefs: [String]) -> [BookmarkRecord] {
        func key(_ record: BookmarkRecord) -> (Double, Double, Double) {
            let locator = record.locator
            if let page = locator.page { return (Double(page), 0, 0) }
            let total = locator.totalProgression ?? 0
            if let href = locator.epubResourceHref, !spineHrefs.isEmpty {
                let resolved = ReadiumDecorationHighlightAdapter.resolveHref(href, against: spineHrefs) ?? href
                if let index = spineHrefs.firstIndex(of: resolved) {
                    return (Double(index), locator.progression ?? 0, total)
                }
                return (Double(spineHrefs.count) + total, 0, 0)
            }
            return (total, locator.progression ?? 0, 0)
        }
        return records.enumerated().sorted { lhs, rhs in
            let (a, b) = (key(lhs.element), key(rhs.element))
            if a != b { return a < b }
            if lhs.element.createdAt != rhs.element.createdAt {
                return lhs.element.createdAt < rhs.element.createdAt
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    // MARK: - Title

    /// A new bookmark's title: the chapter it is in, else its page label
    /// ("Page 12"), else nil (the list then shows its text).
    nonisolated static func title(
        for locator: Locator, tocEntries: [TOCEntry], spineHrefs: [String], pageMap: ReaderPageMap?
    ) -> String? {
        if let index = TOCSheet.matchedEntryIndex(for: locator, in: tocEntries, spineHrefs: spineHrefs) {
            let title = tocEntries[index].title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty { return title }
        }
        if let page = locator.page { return "Page \(page + 1)" }
        if let total = locator.totalProgression, let label = pageMap?.label(forFraction: total) {
            return "Page \(label)"
        }
        return nil
    }
}

// MARK: - EPUB visibility

/// Task 0182: which EPUB bookmarks are on the page on screen.
enum ReaderBookmarkVisibility {
    /// What the page script reports for one quoted bookmark.
    enum QuoteResult: Equatable {
        case onPage, offPage, notFound
    }

    /// The bookmarks in the chapter on screen, resolved against Readium's
    /// reading-order hrefs (local bookmarks store the OPF-relative form, pulled
    /// ones the container-relative form).
    nonisolated static func inChapter(
        _ bookmarks: [BookmarkRecord], currentHref: String, readingOrder: [String]
    ) -> [BookmarkRecord] {
        bookmarks.filter { record in
            guard let href = record.locator.epubResourceHref, !href.isEmpty else { return false }
            let resolved = ReadiumDecorationHighlightAdapter.resolveHref(href, against: readingOrder) ?? href
            return resolved == currentHref
        }
    }

    /// Whether a bookmark with this quote result and progression is on the page.
    /// The text decides when the page script found it; otherwise the saved
    /// progression against the page's progression range (half open, so a
    /// bookmark at the next page's first line is not on this one).
    nonisolated static func isOnPage(
        quote: QuoteResult?, progression: Double?, visible: ClosedRange<Double>?
    ) -> Bool {
        switch quote {
        case .onPage: return true
        case .offPage: return false
        case .notFound, nil:
            guard let progression, let visible else { return false }
            let epsilon = 0.0005
            if visible.upperBound >= 1 - epsilon { return progression >= visible.lowerBound - epsilon }
            return progression >= visible.lowerBound - epsilon && progression < visible.upperBound - epsilon
        }
    }
}
