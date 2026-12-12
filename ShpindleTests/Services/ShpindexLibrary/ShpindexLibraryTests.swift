import CryptoKit
import Foundation
import SwiftData
import Testing
@testable import Shpindle

@MainActor
struct ShpindexLibraryTests {
    // The sync protocol's §7.2 book example, in the shape `GET /v1/books` serves it:
    // `id` and `rev` flattened beside the data, wrapped in `items`. The elided ids and
    // hash are completed so that the three-byte body "abc" verifies.
    private static let list = """
    {
      "items": [{
        "id": "8c1da291-1e35-4ddf-870b-fcfae5b38f22", "rev": 1040,
        "title": "The Left Hand of Darkness", "authors": [{"name": "Ursula K. Le Guin"}],
        "language": "en", "series": "Hainish Cycle", "series_index": 4, "tags": ["sf"],
        "removed": false, "sort_title": "Left Hand of Darkness, The",
        "publisher": "Ace", "published": "1969", "description": "…",
        "identifiers": [{"scheme": "isbn", "value": "9780441478125"}],
        "file": {"sha256": "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "size": 3,
                 "fingerprint": "epub:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad:3",
                 "url": "/v1/books/8c1da291-1e35-4ddf-870b-fcfae5b38f22/file"},
        "cover_url": "/v1/books/8c1da291-1e35-4ddf-870b-fcfae5b38f22/cover", "search_index": "ready",
        "created_at": "2026-12-01T18:02:11Z", "updated_at": "2026-12-04T09:12:40Z"
      }],
      "next_page_token": "opaque+/="
    }
    """
    private static let problem = """
    {"type": "https://github.com/elialbert/booksync/blob/main/docs/specs/sync-protocol.md#15-error-model",
     "title": "Cursor expired", "status": 410, "code": "cursor_expired",
     "detail": "Cursor is older than retained tombstones; perform a full resync.",
     "reason": "pruned", "errors": []}
    """

    @Test func listAndPagination() async throws {
        let fixture = Fixture()
        await fixture.signIn()
        fixture.transport.library = { request in
            let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems
            if query?.contains(URLQueryItem(name: "page_token", value: "opaque+/=")) == true {
                return .init(statusCode: 200, body: Data(#"{"items":[],"next_page_token":null}"#.utf8))
            }
            #expect(query?.contains(URLQueryItem(name: "q", value: "Le Guin & co")) == true)
            #expect(query?.contains(URLQueryItem(name: "sort", value: "recent")) == true)
            #expect(request.headers["Authorization"] == "Bearer secret-token")
            return .init(statusCode: 200, body: Data(Self.list.utf8))
        }
        let first = try await fixture.client.list(search: "Le Guin & co", sort: .recent)
        let book = try #require(first.items.first)
        #expect(book.title == "The Left Hand of Darkness")
        #expect(book.authors.map(\.name) == ["Ursula K. Le Guin"])
        let next = try await fixture.client.list(search: "Le Guin & co", sort: .recent, pageToken: first.nextPageToken)
        #expect(next.items.isEmpty)
        #expect(next.nextPageToken == nil)
    }

    @Test func decodesNullTitleAsUntitled() throws {
        let json = """
        {
          "items": [{
            "id": "8c1da291-1e35-4ddf-870b-fcfae5b38f22",
            "rev": 1040,
            "title": null,
            "authors": [{"name": "Ursula K. Le Guin"}],
            "file": {
              "sha256": "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
              "size": 3,
              "fingerprint": "epub:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad:3"
            },
            "cover_url": null
          }],
          "next_page_token": null
        }
        """
        let page = try JSONDecoder().decode(ShpindexLibraryPage.self, from: Data(json.utf8))
        let book = try #require(page.items.first)
        #expect(book.title == "Untitled")
    }

    private static let nullFilePage = """
    {"items": [
      {"id": "8c1da291-1e35-4ddf-870b-fcfae5b38f22", "rev": 1, "title": "Has File", "authors": [],
       "file": {"sha256": "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "size": 3,
                "fingerprint": "epub:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad:3"},
       "search_index": "ready"},
      {"id": "11111111-1e35-4ddf-870b-fcfae5b38f22", "rev": 2, "title": "No File", "authors": [],
       "file": null, "search_index": null, "cover_url": null}
    ], "next_page_token": null}
    """

    @Test func decodesPageWithNullFileBook() throws {
        let page = try JSONDecoder().decode(ShpindexLibraryPage.self, from: Data(Self.nullFilePage.utf8))
        #expect(page.items.map(\.title) == ["Has File", "No File"])
        #expect(page.items[0].hasFile)
        #expect(page.items[0].file?.validatedFingerprint != nil)
        #expect(!page.items[1].hasFile)
    }

    @Test func nullFileBookIsUnselectableAndTapDoesNothing() async throws {
        let fixture = Fixture()
        await fixture.signIn()
        let page = try JSONDecoder().decode(ShpindexLibraryPage.self, from: Data(Self.nullFilePage.utf8))
        let store = try await fixture.store(holding: nil)
        let model = ShpindexLibraryModel(client: fixture.client, store: store, importer: StubImporter(store: store))
        #expect(model.isSelectable(page.items[0]))
        #expect(!model.isSelectable(page.items[1]))
        await model.select(page.items[1])
        #expect(model.downloads.isEmpty)
        #expect(model.bookToOpen == nil)
    }

    @Test func signedOutAndUnauthorized() async throws {
        let fixture = Fixture()
        await #expect(throws: ShpindexLibraryError.notSignedIn) {
            try await fixture.client.list(search: "", sort: .title)
        }
        #expect(fixture.transport.requests.isEmpty)
        await fixture.signIn()
        // A client belongs to the session it was created in.
        fixture.client = ShpindexLibraryClient(sync: fixture.coordinator, cacheRoot: fixture.directory)
        fixture.transport.library = { _ in
            .init(statusCode: 401, body: Data(#"{"code":"token_revoked"}"#.utf8))
        }
        await #expect(throws: ShpindexSyncError.unauthorized) {
            try await fixture.client.list(search: "", sort: .title)
        }
        #expect(fixture.coordinator.requiresSignIn)
        #expect(fixture.coordinator.lastError == ShpindexSyncCoordinator.reLoginMessage)
        #expect(fixture.tokens.values.isEmpty)
        let count = fixture.transport.requests.count
        await #expect(throws: ShpindexLibraryError.notSignedIn) {
            try await fixture.client.list(search: "", sort: .title)
        }
        #expect(fixture.transport.requests.count == count)
    }

    @Test func protocolProblemIsAnInlineErrorAndKeepsSession() async throws {
        let fixture = Fixture()
        await fixture.signIn()
        fixture.transport.library = { _ in
            .init(statusCode: 410, body: Data(Self.problem.utf8))
        }
        await #expect(throws: ShpindexSyncError.httpError(statusCode: 410, message: "")) {
            try await fixture.client.list(search: "", sort: .title)
        }
        #expect(!fixture.coordinator.requiresSignIn)
    }

    @Test func coverRevalidatesCachedBytes() async throws {
        let fixture = Fixture()
        await fixture.signIn()
        let book = try Self.book()
        let pixels = Data([1, 2, 3])
        fixture.transport.library = { request in
            if request.headers["If-None-Match"] == "\"cover-sha\"" {
                return .init(statusCode: 304)
            }
            return .init(statusCode: 200, headers: ["etag": "\"cover-sha\""], body: pixels)
        }
        let first = try await fixture.client.cover(for: book)
        let second = try await fixture.client.cover(for: book)
        #expect(first == pixels)
        #expect(second == pixels)
        #expect(fixture.transport.requests.last?.headers["If-None-Match"] == "\"cover-sha\"")
    }

    @Test func downloadResumesAfterInterruptionAndRejectsWrongHash() async throws {
        let fixture = Fixture()
        await fixture.signIn()
        let book = try Self.book()
        let etag = "\"sha256:\(book.file?.sha256 ?? "")\""
        fixture.transport.stream = { request, receive in
            #expect(request.headers["Range"] == nil)
            try await receive(.response(.init(statusCode: 200, headers: ["ETag": etag])))
            try await receive(.bytes(Data("a".utf8)))
            throw URLError(.networkConnectionLost)
        }
        await #expect(throws: URLError.self) {
            try await fixture.client.download(book) { _ in }
        }
        fixture.transport.stream = { request, receive in
            #expect(request.headers["Range"] == "bytes=1-")
            #expect(request.headers["If-Range"] == etag)
            try await receive(.response(.init(statusCode: 206, headers: [
                "ETag": etag, "Content-Range": "bytes 1-2/3"
            ])))
            try await receive(.bytes(Data("zz".utf8)))
        }
        // The resumed file is corrupt: it is discarded and fetched again in full.
        let resume = fixture.transport.stream
        var ranges: [String?] = []
        fixture.transport.stream = { request, receive in
            ranges.append(request.headers["Range"])
            if ranges.count == 1 {
                try await resume?(request, receive)
                return
            }
            try await receive(.response(.init(statusCode: 200, headers: ["ETag": etag])))
            try await receive(.bytes(Data("abc".utf8)))
        }
        let file = try await fixture.client.download(book) { _ in }
        #expect(ranges == ["bytes=1-", nil])
        #expect(try Data(contentsOf: file) == Data("abc".utf8))
    }

    @Test func persistentlyCorruptFileIsNeverHandedToImport() async throws {
        let fixture = Fixture()
        await fixture.signIn()
        let book = try Self.book()
        var attempts = 0
        fixture.transport.stream = { _, receive in
            attempts += 1
            try await receive(.response(.init(statusCode: 200, headers: ["ETag": "\"sha256:\(book.file?.sha256 ?? "")\""])))
            try await receive(.bytes(Data("zzz".utf8)))
        }
        var imported = false
        await #expect(throws: ShpindexLibraryError.checksumMismatch) {
            try await fixture.client.withDownload(book, progress: { _ in }) { _ in imported = true }
        }
        #expect(attempts == 2)
        #expect(!imported)
    }

    @Test func modelListsPagesAndLinksTheCopyAlreadyOnThePhone() async throws {
        let fixture = Fixture()
        await fixture.signIn()
        let book = try Self.book()
        let fingerprint = try #require(book.file?.validatedFingerprint)
        let store = try await fixture.store(holding: fingerprint)
        let sandbox = ImportedBookFileURL.resolve(fingerprintKey: fingerprint.canonicalKey, format: "epub")
        try FileManager.default.createDirectory(at: sandbox.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("abc".utf8).write(to: sandbox)
        defer { try? FileManager.default.removeItem(at: sandbox) }
        fixture.transport.library = { request in
            let isNext = request.url.query?.contains("page_token") == true
            return .init(statusCode: 200, body: Data((isNext ? #"{"items":[],"next_page_token":null}"# : Self.list).utf8))
        }
        let model = ShpindexLibraryModel(client: fixture.client, store: store, importer: StubImporter(store: store))

        await model.reload(model.browse)
        #expect(model.books.map(\.id) == [book.id])
        #expect(try await store.fetchSyncedBooks().map(\.bookId) == [book.bookID])
        await model.loadMore()
        #expect(model.nextPage == nil)

        await model.select(book)
        #expect(model.bookToOpen?.fingerprintKey == fingerprint.canonicalKey)
        #expect(model.downloads.isEmpty)
        #expect(!fixture.transport.paths.contains { $0.hasSuffix("/file") })
    }

    @Test func footerPagingContinuesPastPageContainingLocalCopy() async throws {
        let fixture = Fixture()
        await fixture.signIn()
        let page1Book = try Self.book()
        let page1Fingerprint = try #require(page1Book.file?.validatedFingerprint)
        let page2SHA = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
        let page2Fingerprint = try #require(DocumentFingerprint.validated(
            contentSHA256: page2SHA, fileByteCount: 5, format: .epub
        ))
        let store = try await fixture.store(holding: page1Fingerprint)
        _ = try await store.insertBook(.init(
            fingerprintKey: page2Fingerprint.canonicalKey, title: "Already here 2", author: nil,
            coverImagePath: nil, fingerprint: page2Fingerprint,
            provenance: .init(source: .filesApp, importedAt: Date(), originalURLBookmarkData: nil),
            addedAt: Date()
        ))
        let sandbox1 = ImportedBookFileURL.resolve(fingerprintKey: page1Fingerprint.canonicalKey, format: "epub")
        let sandbox2 = ImportedBookFileURL.resolve(fingerprintKey: page2Fingerprint.canonicalKey, format: "epub")
        try FileManager.default.createDirectory(at: sandbox1.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("abc".utf8).write(to: sandbox1)
        try Data("hello".utf8).write(to: sandbox2)
        defer {
            try? FileManager.default.removeItem(at: sandbox1)
            try? FileManager.default.removeItem(at: sandbox2)
        }

        let page2ID = "11111111-2222-4333-8444-555555555555"
        let page3ID = "22222222-3333-4444-8555-666666666666"
        let page2JSON = """
        {
          "items": [{
            "id": "\(page2ID)",
            "rev": 1041,
            "title": "The Dispossessed",
            "authors": [{"name": "Ursula K. Le Guin"}],
            "file": {
              "sha256": "\(page2SHA)",
              "size": 5,
              "fingerprint": "\(page2Fingerprint.canonicalKey)"
            },
            "cover_url": null
          }],
          "next_page_token": "page-3"
        }
        """
        let page3JSON = """
        {
          "items": [{
            "id": "\(page3ID)",
            "rev": 1042,
            "title": "A Wizard of Earthsea",
            "authors": [{"name": "Ursula K. Le Guin"}],
            "file": {
              "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
              "size": 4,
              "fingerprint": "epub:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855:4"
            },
            "cover_url": null
          }],
          "next_page_token": null
        }
        """

        fixture.transport.library = { request in
            let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems
            if query?.contains(URLQueryItem(name: "page_token", value: "opaque+/=")) == true {
                return .init(statusCode: 200, body: Data(page2JSON.utf8))
            }
            if query?.contains(URLQueryItem(name: "page_token", value: "page-3")) == true {
                return .init(statusCode: 200, body: Data(page3JSON.utf8))
            }
            return .init(statusCode: 200, body: Data(Self.list.utf8))
        }

        let model = ShpindexLibraryModel(client: fixture.client, store: store, importer: StubImporter(store: store))

        // Mirror ShpindexLibraryView's footer `ProgressView().task(id: nextPage) { await model.loadMore() }`:
        // fire loadMore once each time nextPage transitions to a new non-nil token.
        @MainActor final class FooterDriver {
            var triggeredToken: String?
            var tasks: [Task<Void, Never>] = []
            let model: ShpindexLibraryModel

            init(model: ShpindexLibraryModel) { self.model = model }

            func observe() {
                withObservationTracking {
                    _ = model.nextPage
                } onChange: {
                    MainActor.assumeIsolated {
                        let task = Task { @MainActor in
                            self.observe()
                            guard let token = self.model.nextPage, token != self.triggeredToken else { return }
                            self.triggeredToken = token
                            await self.model.loadMore()
                        }
                        self.tasks.append(task)
                    }
                }
            }

            func drain() async {
                var index = 0
                while index < tasks.count {
                    await tasks[index].value
                    index += 1
                }
            }
        }

        let driver = FooterDriver(model: model)
        driver.observe()

        await model.reload(model.browse)
        await driver.drain()

        #expect(model.books.map(\.id) == [
            page1Book.id,
            try #require(UUID(uuidString: page2ID)),
            try #require(UUID(uuidString: page3ID))
        ])
        #expect(model.nextPage == nil)
        #expect(Set(try await store.fetchSyncedBooks().map(\.bookId)) == Set([page1Book.bookID, page2ID]))
    }

    @Test func modelQueuesDownloadsAndShowsFailureInline() async throws {
        let fixture = Fixture()
        await fixture.signIn()
        let book = try Self.book()
        let store = try await fixture.store(holding: nil)
        fixture.transport.stream = { _, _ in throw URLError(.notConnectedToInternet) }
        let model = ShpindexLibraryModel(client: fixture.client, store: store, importer: StubImporter(store: store))

        await model.select(book)
        await model.select(book)
        #expect(model.downloads.count == 1)
        await model.waitForDownloads()
        guard case .failed = model.downloads.first?.state else {
            Issue.record("expected an inline failure")
            return
        }
        model.cancel(book.id)
        #expect(model.downloads.isEmpty)
    }

    @Test func tapOnABookThatLooksReadableMidDownloadWaitsInsteadOfOpening() async throws {
        let fixture = Fixture()
        await fixture.signIn()
        let book = try Self.book()
        let fingerprint = try #require(book.file?.fingerprint)
        let store = try await fixture.store(holding: nil)
        let sandbox = ImportedBookFileURL.resolve(fingerprintKey: fingerprint, format: "epub")
        defer { try? FileManager.default.removeItem(at: sandbox) }
        // The transfer never ends on its own: it suspends until the test releases
        // `hold` (teardown) or the download task is cancelled. The latch fires once
        // the transport has been entered.
        let (entered, enter) = AsyncStream.makeStream(of: Void.self)
        let (hold, release) = AsyncStream.makeStream(of: Void.self)
        defer { release.finish() }
        fixture.transport.stream = { _, _ in
            enter.yield()
            for await _ in hold {}   // ends on finish() or cancellation
            try Task.checkCancellation()
        }
        let model = ShpindexLibraryModel(client: fixture.client, store: store, importer: StubImporter(store: store))
        model.isVisible = true

        await model.select(book)
        #expect(model.isDownloading(book.id))
        // Wait (bounded) for the transfer to be under way before the copy appears.
        let didEnter = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                var iterator = entered.makeAsyncIterator()
                return await iterator.next() != nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(30))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        guard didEnter else {
            Issue.record("the transport was never entered")
            model.cancel(book.id)
            await model.waitForDownloads()
            return
        }
        // The importer has put a readable copy in place; verify and link have not finished.
        try FileManager.default.createDirectory(at: sandbox.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("abc".utf8).write(to: sandbox)
        _ = try await store.insertBook(.init(
            fingerprintKey: fingerprint, title: "Mid-download", author: nil, coverImagePath: nil,
            fingerprint: try #require(DocumentFingerprint(canonicalKey: fingerprint)),
            provenance: .init(source: .shpindex, importedAt: Date(), originalURLBookmarkData: nil), addedAt: Date()
        ))
        await model.restore([])   // refreshes the model's view of the local books
        #expect(model.readableCopy(of: book) != nil)

        await model.select(book)

        #expect(model.bookToOpen == nil)
        #expect(model.downloads.count == 1)
        model.cancel(book.id)
        await model.waitForDownloads()
    }

    @Test func tapDownloadsVerifiesImportsLinksAndOpens() async throws {
        let fixture = Fixture()
        await fixture.signIn()
        let book = try Self.book()
        let store = try await fixture.store(holding: nil)
        let sandbox = ImportedBookFileURL.resolve(fingerprintKey: try #require(book.file?.fingerprint), format: "epub")
        defer { try? FileManager.default.removeItem(at: sandbox) }
        fixture.transport.stream = { _, receive in
            try await receive(.response(.init(statusCode: 200, headers: ["ETag": "\"sha256:\(book.file?.sha256 ?? "")\""])))
            try await receive(.bytes(Data("abc".utf8)))
        }
        var refreshes = 0
        let model = ShpindexLibraryModel(
            client: fixture.client, store: store, importer: StubImporter(store: store),
            onImported: { refreshes += 1 }
        )
        model.isVisible = true

        await model.select(book)
        await model.waitForDownloads()

        #expect(model.downloads.isEmpty)
        #expect(refreshes == 1)
        #expect(model.bookToOpen?.fingerprintKey == book.file?.fingerprint)
        #expect(try await store.fetchSyncedBooks().map(\.bookId) == [book.bookID])
    }

    @Test func onlyAUserDownloadRecordsAManualPin() async throws {
        for restore in [false, true] {
            let fixture = Fixture()
            await fixture.signIn()
            let book = try Self.book()
            let store = try await fixture.store(holding: nil)
            let sandbox = ImportedBookFileURL.resolve(fingerprintKey: try #require(book.file?.fingerprint), format: "epub")
            defer { try? FileManager.default.removeItem(at: sandbox) }
            fixture.transport.stream = { _, receive in
                try await receive(.response(.init(statusCode: 200, headers: ["ETag": "\"sha256:\(book.file?.sha256 ?? "")\""])))
                try await receive(.bytes(Data("abc".utf8)))
            }
            var pinned: [UUID] = []
            let model = ShpindexLibraryModel(
                client: fixture.client, store: store, importer: StubImporter(store: store),
                onDownloaded: { pinned.append($0) }
            )
            if restore { await model.restore([book]) } else { await model.select(book) }
            await model.waitForDownloads()
            #expect(pinned == (restore ? [] : [book.id]))
        }
    }

    @Test func tappingARunningRestoreDownloadRecordsThePin() async throws {
        @MainActor final class Tapper { var tap: (@MainActor @Sendable () async -> Void)? }
        struct TappingImporter: BookImporting {
            let inner: any BookImporting
            let tapper: Tapper
            func importFile(at fileURL: URL, source: ImportSource, titleOverride: String?) async throws -> ImportResult {
                await tapper.tap?()   // the user taps while the restore transfer is still running
                return try await inner.importFile(at: fileURL, source: source, titleOverride: titleOverride)
            }
        }
        let fixture = Fixture()
        await fixture.signIn()
        let book = try Self.book()
        let store = try await fixture.store(holding: nil)
        let sandbox = ImportedBookFileURL.resolve(fingerprintKey: try #require(book.file?.fingerprint), format: "epub")
        defer { try? FileManager.default.removeItem(at: sandbox) }
        fixture.transport.stream = { _, receive in
            try await receive(.response(.init(statusCode: 200, headers: ["ETag": "\"sha256:\(book.file?.sha256 ?? "")\""])))
            try await receive(.bytes(Data("abc".utf8)))
        }
        let tapper = await Tapper()
        var pinned: [UUID] = []
        let model = ShpindexLibraryModel(
            client: fixture.client, store: store,
            importer: TappingImporter(inner: StubImporter(store: store), tapper: tapper),
            onDownloaded: { pinned.append($0) }
        )
        await MainActor.run { tapper.tap = { await model.select(book) } }
        await model.restore([book])
        await model.waitForDownloads()
        #expect(pinned == [book.id])
    }

    @Test func theManualPinIsRecordedBeforeTheCopyIsImported() async throws {
        struct Failing: BookImporting {
            func importFile(at fileURL: URL, source: ImportSource, titleOverride: String?) async throws -> ImportResult {
                throw ShpindexLibraryError.importFailed
            }
        }
        let fixture = Fixture()
        await fixture.signIn()
        let book = try Self.book()
        let store = try await fixture.store(holding: nil)
        fixture.transport.stream = { _, receive in
            try await receive(.response(.init(statusCode: 200, headers: ["ETag": "\"sha256:\(book.file?.sha256 ?? "")\""])))
            try await receive(.bytes(Data("abc".utf8)))
        }
        var pinned: [UUID] = []
        let model = ShpindexLibraryModel(
            client: fixture.client, store: store, importer: Failing(), onDownloaded: { pinned.append($0) }
        )
        await model.select(book)
        await model.waitForDownloads()
        #expect(pinned == [book.id])
        #expect(try await store.fetchSyncedBooks().isEmpty)
    }

    @Test func dedupesByRenditionIdentity() throws {
        let book = try Self.book()
        let unrelated = localItem(key: "epub:other:3")
        let local = localItem(key: try #require(book.file?.fingerprint))
        #expect(book.localCopy(in: [unrelated, local]) == local)
        #expect(book.localCopy(in: [unrelated]) == nil)
    }

    @Test func existingBookLinksWithoutDownloadAndInkUsesServerID() async throws {
        let fixture = Fixture()
        await fixture.signIn()
        let book = try Self.book()
        let fingerprint = try #require(book.file?.validatedFingerprint)
        let store = try await fixture.store(holding: fingerprint)
        let now = Date()

        let local = try #require(book.localCopy(in: await store.fetchAllLibraryBooks()))
        try await fixture.client.link(book, to: local, store: store)
        try await fixture.client.link(book, to: local, store: store)
        let links = try await store.fetchSyncedBooks()
        #expect(links.count == 1)
        #expect(links.first?.bookId == book.bookID)
        #expect(links.first?.fileSha256 == book.file?.sha256)
        #expect(try await store.fetchAllLibraryBooks().count == 1)
        #expect(!fixture.transport.paths.contains { $0.hasSuffix("/file") })

        let ink = InkAnnotationRecord(
            id: UUID(), bookId: fingerprint.canonicalKey, bookFingerprintKey: fingerprint.canonicalKey,
            fileSha256: fingerprint.contentSHA256,
            locator: try InkAnchorBuilder.makeAnchor(
                href: "OEBPS/ch01.xhtml", progression: 0.42, totalProgression: 0.51, position: 12
            ),
            color: "yellow", opacity: 0.35, width: 0.03,
            strokes: [try InkStroke(flatCoordinates: [1200, 3400, 2400, 3420])],
            layout: try InkLayout(aspectRatio: 0.65, fontSize: 18.0), clientData: nil,
            rev: 0, deleted: false, clientCreatedAt: now, createdAt: now, updatedAt: now
        )
        let op = try await store.saveLocalInkUpsert(ink)
        #expect(op.bookId == book.bookID)

        try await store.deleteBook(fingerprintKey: fingerprint.canonicalKey)
        let remaining = try await store.fetchAllLibraryBooks()
        #expect(book.localCopy(in: remaining) == nil)
        #expect(try await store.fetchSyncedBooks().first?.bookId == book.bookID)
    }

    @Test func selectAllCoversEveryPageOfTheCurrentSearchExceptBooksOnThePhone() async throws {
        let fixture = Fixture()
        await fixture.signIn()
        let owned = Shelf(1), second = Shelf(2), third = Shelf(3), other = Shelf(4)
        defer { Shelf.remove([owned]) }
        let store = try await fixture.store(holding: owned.fingerprint)
        try owned.writeToSandbox()
        fixture.transport.library = { request in
            let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems
            func value(_ name: String) -> String? { query?.first { $0.name == name }?.value }
            if value("q") == "other" { return Shelf.page([other]) }
            if value("page_token") == "next" { return Shelf.page([third]) }
            return Shelf.page([owned, second], next: "next")
        }
        let model = ShpindexLibraryModel(client: fixture.client, store: store, importer: StubImporter(store: store))
        await model.reload(model.browse)
        model.beginSelection()

        model.toggleSelection(try owned.book())
        #expect(model.selectedBooks.isEmpty)
        #expect(!model.isSelectable(try owned.book()))
        #expect(!model.allResultsSelected)

        await model.selectAllResults()
        #expect(model.selectedBooks.map(\.id) == [second.id, third.id])
        #expect(model.allResultsSelected)
        #expect(model.selectionNotice == nil)

        // A new search: "Select All" and "Deselect All" act on its results only.
        model.browse.search = "other"
        await model.reload(model.browse)
        #expect(!model.allResultsSelected)
        await model.selectAllResults()
        #expect(model.selectedBooks.map(\.id) == [second.id, third.id, other.id])
        model.deselectResults()
        #expect(model.selectedBooks.map(\.id) == [second.id, third.id])
        model.toggleSelection(try other.book())
        model.toggleSelection(try other.book())
        #expect(model.selectedBooks.map(\.id) == [second.id, third.id])

        model.endSelection()
        model.beginSelection()
        #expect(model.selectedBooks.isEmpty)
        model.toggleSelection(try other.book())
        model.close()
        #expect(model.selection == nil)
    }

    @Test func selectAllIsBoundedAndSaysSo() async throws {
        let fixture = Fixture()
        await fixture.signIn()
        let store = try await fixture.store(holding: nil)
        var pages = 0
        // A server that never stops paging.
        fixture.transport.library = { _ in
            pages += 1
            return Shelf.page([Shelf(pages)], next: "page-\(pages)")
        }
        let model = ShpindexLibraryModel(client: fixture.client, store: store, importer: StubImporter(store: store))
        await model.reload(model.browse)
        model.beginSelection()

        await model.selectAllResults()

        #expect(pages == 21)
        #expect(model.selectedBooks.count == 21)
        #expect(model.selectionNotice != nil)
        #expect(!model.allResultsSelected)
    }

    @Test func batchRunsThreeAtATimeAndAFailureDoesNotStopTheRest() async throws {
        let fixture = Fixture()
        await fixture.signIn()
        let shelf = (1...7).map { Shelf($0) }
        let broken = shelf[1]
        defer { Shelf.remove(shelf) }
        let store = try await fixture.store(holding: nil)
        fixture.transport.library = { _ in Shelf.page(shelf) }
        var running = 0, peak = 0, held = true, offline = true
        fixture.transport.stream = { request, receive in
            running += 1
            peak = max(peak, running)
            defer { running -= 1 }
            while held { try await Task.sleep(for: .milliseconds(5)) }
            let item = try #require(shelf.first { request.url.path.contains($0.bookID) })
            if offline, item.id == broken.id { throw URLError(.networkConnectionLost) }
            try await item.send(to: receive)
        }
        var refreshes = 0
        let model = ShpindexLibraryModel(
            client: fixture.client, store: store, importer: StubImporter(store: store),
            onImported: { refreshes += 1 }
        )
        model.isVisible = true
        await model.reload(model.browse)
        model.beginSelection()
        await model.selectAllResults()

        model.downloadSelected()
        #expect(model.selection == nil)
        #expect(model.downloads.count == 7)
        while running < 3 { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(running == 3)
        #expect(!model.isSelectable(try shelf[6].book()))
        // Leaving the screen does not stop the queue.
        model.close()
        model.isVisible = true
        held = false
        await model.waitForDownloads()

        #expect(peak == 3)
        #expect(refreshes == 6)
        #expect(model.downloads.map(\.id) == [broken.id])
        guard case .failed = model.downloads.first?.state else {
            Issue.record("expected the broken book to be listed as failed")
            return
        }
        #expect(model.isSelectable(try broken.book()))
        #expect(model.bookToOpen == nil)

        offline = false
        model.retryFailed()
        await model.waitForDownloads()
        #expect(model.downloads.isEmpty)
        #expect(refreshes == 7)
        #expect(model.bookToOpen == nil)
        #expect(try await store.fetchAllLibraryBooks().count == 7)
    }

    @Test func cancellingARunningDownloadFreesItsSlotAndItCanBeQueuedAgain() async throws {
        let fixture = Fixture()
        await fixture.signIn()
        let shelf = (1...4).map { Shelf($0) }
        defer { Shelf.remove(shelf) }
        let store = try await fixture.store(holding: nil)
        fixture.transport.library = { _ in Shelf.page(shelf) }
        var started: [String] = []
        var held = true
        fixture.transport.stream = { request, receive in
            let item = try #require(shelf.first { request.url.path.contains($0.bookID) })
            started.append(item.bookID)
            while held { try await Task.sleep(for: .milliseconds(5)) }
            try await item.send(to: receive)
        }
        let model = ShpindexLibraryModel(client: fixture.client, store: store, importer: StubImporter(store: store))
        await model.reload(model.browse)
        model.beginSelection()
        await model.selectAllResults()
        model.downloadSelected()
        while started.count < 3 { try await Task.sleep(for: .milliseconds(5)) }

        model.cancel(shelf[0].id)
        await model.select(try shelf[0].book())
        while started.count < 4 { try await Task.sleep(for: .milliseconds(5)) }
        held = false
        await model.waitForDownloads()

        #expect(model.downloads.isEmpty)
        #expect(try await store.fetchAllLibraryBooks().count == 4)
    }

    private func localItem(key: String) -> LibraryBookItem {
        .init(fingerprintKey: key, title: "Existing", author: nil, coverImagePath: nil,
              format: "epub", fileByteCount: 3, addedAt: Date(), lastOpenedAt: nil,
              isFavorite: false)
    }

    private static func book() throws -> ShpindexLibraryBook {
        try #require(JSONDecoder().decode(ShpindexLibraryPage.self, from: Data(list.utf8)).items.first)
    }
}

@MainActor
private final class Fixture {
    let transport = AccountTransport()
    let tokens = MemoryTokens()
    let coordinator: ShpindexSyncCoordinator
    lazy var client = ShpindexLibraryClient(sync: coordinator, cacheRoot: directory)
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    init() {
        coordinator = ShpindexSyncCoordinator(
            defaults: UserDefaults(suiteName: "ShpindexLibraryTests.\(UUID())")!,
            tokens: tokens, transport: transport, makeSync: { _, _ in {} }
        )
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    func store(holding fingerprint: DocumentFingerprint?) async throws -> PersistenceActor {
        let store = PersistenceActor(modelContainer: try ModelContainer(
            for: Schema(SchemaV16.models),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        ))
        let account = try #require(coordinator.account)
        _ = try await store.prepareInkSyncAccount(account.tokenKey, reset: false)
        guard let fingerprint else { return store }
        _ = try await store.insertBook(.init(
            fingerprintKey: fingerprint.canonicalKey, title: "Already here", author: nil,
            coverImagePath: nil, fingerprint: fingerprint,
            provenance: .init(source: .filesApp, importedAt: Date(), originalURLBookmarkData: nil),
            addedAt: Date()
        ))
        return store
    }

    func signIn() async {
        await coordinator.signIn(server: "https://example.test", username: "reader", password: "password")
    }
}

/// Stands in for `BookImporter`: copies the file into the sandbox and inserts the row.
private struct StubImporter: BookImporting {
    let store: PersistenceActor

    func importFile(at fileURL: URL, source: ImportSource, titleOverride: String?) async throws -> ImportResult {
        let data = try Data(contentsOf: fileURL)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let fingerprint = try #require(DocumentFingerprint.validated(
            contentSHA256: hash, fileByteCount: Int64(data.count), format: .epub
        ))
        let sandbox = ImportedBookFileURL.resolve(fingerprintKey: fingerprint.canonicalKey, format: "epub")
        try FileManager.default.createDirectory(at: sandbox.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: sandbox)
        let provenance = ImportProvenance(source: source, importedAt: Date(), originalURLBookmarkData: nil)
        _ = try await store.insertBook(.init(
            fingerprintKey: fingerprint.canonicalKey, title: titleOverride ?? "Book", author: nil,
            coverImagePath: nil, fingerprint: fingerprint, provenance: provenance,
            addedAt: Date()
        ))
        return ImportResult(
            fingerprintKey: fingerprint.canonicalKey, title: titleOverride ?? "Book", author: nil,
            fingerprint: fingerprint, provenance: provenance, isDuplicate: false
        )
    }
}

/// A tiny server book whose file body is unique to its number.
private struct Shelf: Sendable {
    let number: Int
    init(_ number: Int) { self.number = number }

    var id: UUID { UUID(uuid: (0, 0, 0, 0, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, UInt8(number))) }
    var bookID: String { id.uuidString.lowercased() }
    var body: Data { Data("book-\(number)".utf8) }
    var sha: String { SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined() }
    var key: String { "epub:\(sha):\(body.count)" }
    var fingerprint: DocumentFingerprint? {
        .validated(contentSHA256: sha, fileByteCount: Int64(body.count), format: .epub)
    }
    var json: String {
        #"{"id":"\#(bookID)","rev":1,"title":"Book \#(number)","file":{"sha256":"\#(sha)","size":\#(body.count),"fingerprint":"\#(key)"}}"#
    }

    func book() throws -> ShpindexLibraryBook {
        try JSONDecoder().decode(ShpindexLibraryBook.self, from: Data(json.utf8))
    }

    @MainActor
    func send(to receive: ShpindexStreamReceiver) async throws {
        try await receive(.response(.init(statusCode: 200, headers: ["ETag": "\"sha256:\(sha)\""])))
        try await receive(.bytes(body))
    }

    func writeToSandbox() throws {
        let url = ImportedBookFileURL.resolve(fingerprintKey: key, format: "epub")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try body.write(to: url)
    }

    static func remove(_ items: [Shelf]) {
        for item in items {
            try? FileManager.default.removeItem(at: ImportedBookFileURL.resolve(fingerprintKey: item.key, format: "epub"))
        }
    }

    static func page(_ items: [Shelf], next: String? = nil) -> ShpindexHTTPResponse {
        let token = next.map { "\"\($0)\"" } ?? "null"
        let body = "{\"items\":[\(items.map(\.json).joined(separator: ","))],\"next_page_token\":\(token)}"
        return .init(statusCode: 200, body: Data(body.utf8))
    }
}
