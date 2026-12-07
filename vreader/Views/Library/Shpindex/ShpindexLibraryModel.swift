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

    struct Download: Identifiable {
        let book: ShpindexLibraryBook
        var id: UUID { book.id }
        var state = State.queued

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
    /// A book ready to be opened; the view hands it to the library and clears it.
    var bookToOpen: LibraryBookItem?
    /// False while the sheet is closed, so a finishing download never takes over the screen.
    var isVisible = false

    let client: ShpindexLibraryClient
    private let store: PersistenceActor
    private let importer: any BookImporting
    private let onImported: @MainActor () async -> Void
    private var activeID: UUID?
    /// Only the most recently tapped book opens itself when its download finishes.
    private var openID: UUID?
    private(set) var worker: Task<Void, Never>?
    private var listRequest = UUID()
    private static let logger = Logger(subsystem: "com.vreader.app", category: "ShpindexLibrary")

    init(
        client: ShpindexLibraryClient, store: PersistenceActor, importer: any BookImporting,
        onImported: @escaping @MainActor () async -> Void = {}
    ) {
        self.client = client
        self.store = store
        self.importer = importer
        self.onImported = onImported
    }

    func close() {
        isVisible = false
        openID = nil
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
        if let local = readableCopy(of: book) {
            openID = nil
            await link(book, to: local)
            bookToOpen = local
            return
        }
        openID = book.id
        guard !downloads.contains(where: { $0.id == book.id }) else { return }
        downloads.append(Download(book: book))
        startNextDownload()
    }

    func retry(_ download: Download) {
        openID = download.id
        update(download.id, state: .queued)
        startNextDownload()
    }

    func cancel(_ id: UUID) {
        downloads.removeAll { $0.id == id }
        if activeID == id { worker?.cancel() }
    }

    func stop() {
        downloads.removeAll()
        openID = nil
        worker?.cancel()
    }

    private func update(_ id: UUID, state: Download.State) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        downloads[index].state = state
    }

    private func startNextDownload() {
        guard worker == nil, let next = downloads.first(where: {
            if case .queued = $0.state { return true }
            return false
        }) else { return }

        activeID = next.id
        update(next.id, state: .active(0))
        worker = Task {
            defer {
                worker = nil
                activeID = nil
                startNextDownload()
            }
            do {
                let local = try await obtainLocalCopy(next.book)
                try client.checkSession()
                downloads.removeAll { $0.id == next.id }
                await onImported()
                if openID == next.id, isVisible { bookToOpen = local }
            } catch {
                guard !Task.isCancelled else { return }
                update(next.id, state: .failed(ShpindexLibraryError.message(for: error)))
            }
        }
    }

    private func obtainLocalCopy(_ book: ShpindexLibraryBook) async throws -> LibraryBookItem {
        try client.checkSession()
        localBooks = try await store.fetchAllLibraryBooks()
        if let local = readableCopy(of: book) {
            try await client.link(book, to: local, store: store)
            return local
        }

        return try await client.withDownload(book, progress: { self.update(book.id, state: .active($0)) }) { file in
            try client.checkSession()
            _ = try await importer.importFile(at: file, source: .shpindex, titleOverride: book.title)
            localBooks = try await store.fetchAllLibraryBooks()
            guard let local = book.localCopy(in: localBooks) else { throw ShpindexLibraryError.importFailed }
            try await client.link(book, to: local, store: store)
            return local
        }
    }
}
