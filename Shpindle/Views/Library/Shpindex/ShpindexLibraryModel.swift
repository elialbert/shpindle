import Foundation
import Observation
import OSLog

@MainActor
@Observable
final class ShpindexLibraryModel: Identifiable {
    struct Browse: Equatable {
        var search = ""
        var sort = ShpindexLibrarySort.title
    }

    /// Multi-select. Books stay selected across searches until select mode ends.
    struct Selection {
        fileprivate(set) var books: [UUID: ShpindexLibraryBook] = [:]
        /// Selection order, which is also download order.
        fileprivate(set) var order: [UUID] = []

        fileprivate mutating func insert(_ book: ShpindexLibraryBook) {
            if books.updateValue(book, forKey: book.id) == nil { order.append(book.id) }
        }

        fileprivate mutating func remove(_ id: UUID) {
            if books.removeValue(forKey: id) != nil { order.removeAll { $0 == id } }
        }
    }

    static let maxConcurrentDownloads = 3
    /// Bounds "Select All", which pages through the server's results.
    static let selectAllLimit = 500
    private static let selectAllPageLimit = 20

    struct Download: Identifiable {
        let book: ShpindexLibraryBook
        var id: UUID { book.id }
        var state = State.queued
        /// Queued from select mode: it never opens itself, not even on retry.
        var isBatch = false
        /// The user asked for this download (tap or select mode); restore is automatic.
        var isManual = true

        enum State {
            case queued
            case active(Double)
            case failed(String)
        }
    }

    var browse = Browse()
    private(set) var books: [ShpindexLibraryBook] = []
    private(set) var nextPage: String?
    private(set) var listError: String?
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    private(set) var localBooks: [LibraryBookItem] = []
    private(set) var downloads: [Download] = []
    /// Non-nil while in select mode.
    private(set) var selection: Selection?
    private(set) var isSelectingAll = false
    /// Set when "Select All" could not cover every result.
    private(set) var selectionNotice: String?
    /// A book ready to be opened; the view hands it to the library and clears it.
    var bookToOpen: LibraryBookItem?
    /// False while the sheet is closed, so a finishing download never takes over the screen.
    var isVisible = false

    let client: ShpindexLibraryClient
    private let store: PersistenceActor
    private let importer: any BookImporting
    private let onImported: @MainActor () async -> Void
    /// A book was downloaded from this sheet (a manual pin, §21.2).
    private let onDownloaded: @MainActor (UUID) -> Void
    /// Runs inside the transfer gate when a transfer fails, so a rollback finishes before a waiting caller looks.
    private let rollback: (@MainActor (ShpindexLibraryBook) async -> Void)?
    private var workers: [UUID: (task: Task<Void, Never>, fingerprint: String?)] = [:]
    /// Only the most recently tapped book opens itself when its download finishes.
    private var openID: UUID?
    private var listRequest = UUID()
    private static let logger = TailLogger(subsystem: "com.elialbert.shpindle", category: "ShpindexLibrary")

    init(
        client: ShpindexLibraryClient, store: PersistenceActor, importer: any BookImporting,
        onImported: @escaping @MainActor () async -> Void = {},
        onDownloaded: @escaping @MainActor (UUID) -> Void = { _ in },
        rollback: (@MainActor (ShpindexLibraryBook) async -> Void)? = nil
    ) {
        self.rollback = rollback
        self.client = client
        self.store = store
        self.importer = importer
        self.onImported = onImported
        self.onDownloaded = onDownloaded
    }

    func close() {
        isVisible = false
        openID = nil
        endSelection()
    }

    // MARK: - Selection

    func beginSelection() {
        openID = nil
        selection = Selection()
        selectionNotice = nil
    }

    func endSelection() {
        selection = nil
        selectionNotice = nil
    }

    /// False for books already on the phone and books already on their way.
    func isSelectable(_ book: ShpindexLibraryBook) -> Bool {
        book.hasFile && readableCopy(of: book) == nil && !isDownloading(book.id)
    }

    func isDownloading(_ id: UUID) -> Bool {
        downloads.contains {
            guard $0.id == id else { return false }
            if case .failed = $0.state { return false }
            return true
        }
    }

    func isSelected(_ book: ShpindexLibraryBook) -> Bool {
        selection?.books[book.id] != nil && isSelectable(book)
    }

    var selectedBooks: [ShpindexLibraryBook] {
        guard let selection else { return [] }
        return selection.order.compactMap { selection.books[$0] }.filter(isSelectable)
    }

    /// True when every selectable result is loaded and selected.
    var allResultsSelected: Bool {
        let selectable = books.filter(isSelectable)
        return nextPage == nil && !selectable.isEmpty && selectable.allSatisfy(isSelected)
    }

    func toggleSelection(_ book: ShpindexLibraryBook) {
        if selection?.books[book.id] != nil {
            selection?.remove(book.id)
        } else if isSelectable(book) {
            selection?.insert(book)
        }
    }

    /// Deselects the current results only; picks from other searches stay.
    func deselectResults() {
        for book in books { selection?.remove(book.id) }
        selectionNotice = nil
    }

    /// Selects every result of the current search, loading the pages not yet shown.
    func selectAllResults() async {
        guard selection != nil, hasLoaded, !isSelectingAll else { return }
        isSelectingAll = true
        selectionNotice = nil
        defer { isSelectingAll = false }
        let request = listRequest
        var pages = 0
        while nextPage != nil, books.count < Self.selectAllLimit, pages < Self.selectAllPageLimit {
            if isLoading {
                // The list footer is fetching this page already.
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            } else {
                await loadMore()
                pages += 1
            }
            guard request == listRequest, selection != nil else { return }
            if listError != nil { break }
        }
        for book in books.prefix(Self.selectAllLimit) where isSelectable(book) { selection?.insert(book) }
        if nextPage != nil || books.count > Self.selectAllLimit {
            let count = min(books.count, Self.selectAllLimit)
            selectionNotice = "Select All covered only the first \(count) results."
        }
    }

    func downloadSelected() {
        let chosen = selectedBooks
        endSelection()
        openID = nil
        for book in chosen {
            // A book that failed earlier goes to the back of the queue again.
            downloads.removeAll { $0.id == book.id }
            downloads.append(Download(book: book, isBatch: true))
        }
        startDownloads()
    }

    /// New-device restore (task 92): queues these books like a select-mode download,
    /// so they never open themselves. Books already here or on their way are skipped.
    /// Returns how many were queued.
    @discardableResult
    func restore(_ chosen: [ShpindexLibraryBook]) async -> Int {
        if let fetched = try? await store.fetchAllLibraryBooks() { localBooks = fetched }
        var queued = 0
        for book in chosen where book.hasFile && readableCopy(of: book) == nil && !isDownloading(book.id) {
            downloads.removeAll { $0.id == book.id }
            downloads.append(Download(book: book, isBatch: true, isManual: false))
            queued += 1
        }
        if queued > 0 { startDownloads() }
        return queued
    }

    func readableCopy(of book: ShpindexLibraryBook) -> LibraryBookItem? {
        guard let local = book.localCopy(in: localBooks),
              FileManager.default.isReadableFile(atPath: local.resolvedFileURL.path) else { return nil }
        return local
    }

    func reload(_ query: Browse, debounce: Bool = false) async {
        let request = UUID()
        listRequest = request
        books = []
        nextPage = nil
        hasLoaded = false
        listError = nil
        isLoading = true
        defer { if listRequest == request, isLoading { isLoading = false } }
        do {
            if debounce, !query.search.isEmpty { try await Task.sleep(for: .milliseconds(300)) }
            let local = try await store.fetchAllLibraryBooks()
            try Task.checkCancellation()
            guard request == listRequest else { return }
            localBooks = local
            await fetch(query, token: nil, request: request)
        } catch {
            guard request == listRequest, !Task.isCancelled else { return }
            listError = ShpindexLibraryError.message(for: error)
        }
    }

    func loadMore() async {
        guard !isLoading, let token = nextPage else { return }
        let request = listRequest
        isLoading = true
        listError = nil
        defer { if listRequest == request, isLoading { isLoading = false } }
        await fetch(browse, token: token, request: request)
    }

    private func fetch(_ query: Browse, token: String?, request: UUID) async {
        do {
            let page = try await client.list(
                search: query.search.trimmingCharacters(in: .whitespacesAndNewlines),
                sort: query.sort, pageToken: token
            )
            guard request == listRequest, query == browse, !Task.isCancelled else { return }
            await linkLocalCopies(page.items)
            guard request == listRequest, query == browse, !Task.isCancelled else { return }
            var ids = Set(books.map(\.id))
            books.append(contentsOf: page.items.filter { ids.insert($0.id).inserted })
            hasLoaded = true
            isLoading = false
            nextPage = page.nextPageToken == token ? nil : page.nextPageToken
        } catch {
            guard request == listRequest, query == browse, !Task.isCancelled else { return }
            listError = ShpindexLibraryError.message(for: error)
        }
    }

    /// Books the phone already has (same sha256) are linked to the server copy as they are listed.
    private func linkLocalCopies(_ items: [ShpindexLibraryBook]) async {
        for book in items {
            guard !Task.isCancelled else { return }
            if let local = readableCopy(of: book) { await link(book, to: local) }
        }
    }

    private func link(_ book: ShpindexLibraryBook, to local: LibraryBookItem) async {
        do {
            try await client.link(book, to: local, store: store)
        } catch {
            Self.logger.error("Could not link a local book to its Shpindex copy")
        }
    }

    /// A tap on a server book: opens the phone's copy at once, otherwise queues a download.
    func select(_ book: ShpindexLibraryBook) async {
        guard book.hasFile else { return }
        // A copy that is mid-download may already look readable (imported, not yet verified and
        // linked): wait for the download rather than opening it early.
        if let index = downloads.firstIndex(where: { $0.id == book.id }), isDownloading(book.id) {
            openID = book.id
            downloads[index].isManual = true
            return
        }
        // A library tap may be downloading this book in another model: its imported `.local` copy
        // is not verified or linked yet and may roll back, so queue behind it on the transfer gate.
        if !ShpindexTransferGate.shared.isBusy(book.bookID), let local = readableCopy(of: book) {
            openID = nil
            await link(book, to: local)
            bookToOpen = local
            return
        }
        openID = book.id
        if let index = downloads.firstIndex(where: { $0.id == book.id }) {
            downloads[index].isManual = true   // the user asked now, even if restore queued it
            return
        }
        downloads.append(Download(book: book))
        startDownloads()
    }

    func retry(_ download: Download) {
        if !download.isBatch { openID = download.id }
        update(download.id, state: .queued)
        startDownloads()
    }

    func retryFailed() {
        for index in downloads.indices {
            if case .failed = downloads[index].state {
                downloads[index].state = .queued
                downloads[index].isBatch = true
            }
        }
        startDownloads()
    }

    func cancel(_ id: UUID) {
        downloads.removeAll { $0.id == id }
        workers[id]?.task.cancel()
    }

    func stop() {
        downloads.removeAll()
        openID = nil
        endSelection()
        for worker in workers.values { worker.task.cancel() }
    }

    /// Returns once nothing is running or queued to run.
    func waitForDownloads() async {
        while let worker = workers.values.first { await worker.task.value }
    }

    private func update(_ id: UUID, state: Download.State) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        downloads[index].state = state
    }

    /// Fills the free slots from the queue, oldest first.
    private func startDownloads() {
        while workers.count < Self.maxConcurrentDownloads, let next = downloads.first(where: { download in
            guard case .queued = download.state else { return false }
            // A cancelled transfer of this book may still be unwinding, and two server
            // entries for one file must not import it at the same time.
            return workers[download.id] == nil
                && !workers.values.contains { $0.fingerprint == download.book.file?.fingerprint }
        }) {
            start(next)
        }
    }

    private func start(_ next: Download) {
        update(next.id, state: .active(0))
        let task = Task {
            defer {
                workers[next.id] = nil
                startDownloads()
            }
            do {
                let local = try await obtainLocalCopy(next.book) { [weak self] in
                    // Read when asked: a tap on a running restore download makes it manual.
                    self?.downloads.first { $0.id == next.id }?.isManual ?? next.isManual
                }
                try client.checkSession()
                downloads.removeAll { $0.id == next.id }
                await onImported()
                if openID == next.id, isVisible, selection == nil { bookToOpen = local }
            } catch {
                guard !Task.isCancelled else { return }
                update(next.id, state: .failed(ShpindexLibraryError.message(for: error)))
            }
        }
        workers[next.id] = (task, next.book.file?.fingerprint)
    }

    /// One transfer per server book at a time, across every model: the Shpindex sheet and a
    /// library tap share the same temp file. The later caller waits, then finds the finished copy.
    private func obtainLocalCopy(_ book: ShpindexLibraryBook, isManual: @MainActor () -> Bool) async throws -> LibraryBookItem {
        let key = book.bookID
        await ShpindexTransferGate.shared.acquire(key)
        defer { ShpindexTransferGate.shared.release(key) }
        do {
            return try await transferLocalCopy(book, isManual: isManual)
        } catch {
            await rollback?(book)
            throw error
        }
    }

    private func transferLocalCopy(_ book: ShpindexLibraryBook, isManual: @MainActor () -> Bool) async throws -> LibraryBookItem {
        try client.checkSession()
        localBooks = try await store.fetchAllLibraryBooks()
        if let local = readableCopy(of: book) {
            try await client.link(book, to: local, store: store)
            return local
        }

        let progress: (Double) -> Void = { fraction in
            // A cancelled transfer must not mark a newly queued entry as running.
            if !Task.isCancelled { self.update(book.id, state: .active(fraction)) }
        }
        return try await client.withDownload(book, progress: progress) { file in
            try client.checkSession()
            // §21.2: the user's choice is durable before the copy is imported and linked.
            var recorded = false
            if isManual() { onDownloaded(book.id); recorded = true }
            _ = try await importer.importFile(at: file, source: .shpindex, titleOverride: book.title)
            localBooks = try await store.fetchAllLibraryBooks()
            guard let local = book.localCopy(in: localBooks) else { throw ShpindexLibraryError.importFailed }
            try await client.linkImported(book, to: local, store: store)
            // Tapped while the transfer ran: still the user's choice.
            if !recorded, isManual() { onDownloaded(book.id) }
            return local
        }
    }
}

/// Serializes downloads of the same server book (task 0128 review): a second caller waits for
/// the first to finish instead of opening the same partial file.
@MainActor
final class ShpindexTransferGate {
    static let shared = ShpindexTransferGate()
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    func acquire(_ key: String) async {
        if waiters[key] == nil {
            waiters[key] = []
            return
        }
        await withCheckedContinuation { waiters[key, default: []].append($0) }
    }

    /// True while a transfer of this server book holds the gate (or others wait for it).
    func isBusy(_ key: String) -> Bool { waiters[key] != nil }

    func release(_ key: String) {
        guard var queue = waiters[key], !queue.isEmpty else {
            waiters[key] = nil
            return
        }
        let next = queue.removeFirst()
        waiters[key] = queue
        next.resume()
    }
}
