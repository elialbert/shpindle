import CryptoKit
import Foundation
import OSLog

struct ShpindexLibraryPage: Decodable, Sendable {
    let items: [ShpindexLibraryBook]
    let nextPageToken: String?

    private enum CodingKeys: String, CodingKey {
        case items
        case nextPageToken = "next_page_token"
    }
}

struct ShpindexLibraryBook: Decodable, Identifiable, Sendable {
    struct Author: Decodable, Sendable {
        let name: String
    }

    struct File: Decodable, Sendable {
        let sha256: String
        let size: Int64
        let fingerprint: String

        var validatedFingerprint: DocumentFingerprint? {
            guard size > 0, let identity = DocumentFingerprint.validated(
                contentSHA256: sha256, fileByteCount: size, format: .epub
            ), identity.canonicalKey == fingerprint, identity.contentSHA256 == sha256 else { return nil }
            return identity
        }
    }

    private struct RawAuthor: Decodable {
        let name: String?
    }

    let id: UUID
    let rev: Int64
    let title: String
    let authors: [Author]
    let coverURL: String?
    /// Nil for a book the server holds no EPUB for (`file: null`); it lists but cannot be fetched.
    let file: File?

    private enum CodingKeys: String, CodingKey {
        case id, rev, title, authors, file
        case coverURL = "cover_url"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        rev = try container.decode(Int64.self, forKey: .rev)
        if let decodedTitle = try container.decodeIfPresent(String.self, forKey: .title),
           !decodedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            title = decodedTitle
        } else {
            title = "Untitled"
        }
        let rawAuthors = try container.decodeIfPresent([RawAuthor].self, forKey: .authors) ?? []
        authors = rawAuthors.compactMap { author in
            guard let name = author.name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return Author(name: name)
        }
        coverURL = try container.decodeIfPresent(String.self, forKey: .coverURL)
        file = try container.decodeIfPresent(File.self, forKey: .file)
    }

    var hasFile: Bool { file != nil }

    var bookID: String { id.uuidString.lowercased() }
    var path: String { "/v1/books/\(bookID)" }

    func localCopy(in books: [LibraryBookItem]) -> LibraryBookItem? {
        guard let key = file?.validatedFingerprint?.canonicalKey else { return nil }
        return books.first { $0.fingerprintKey == key && $0.isReadable }
    }
}

enum ShpindexLibrarySort: String, CaseIterable, Identifiable {
    case title, added, recent
    var id: Self { self }
    var label: String {
        switch self {
        case .title: "Title"
        case .added: "Date added"
        case .recent: "Recently read"
        }
    }
}

enum ShpindexLibraryError: Error, Equatable {
    case notSignedIn
    case invalidBook
    case incompleteDownload
    case checksumMismatch
    case importFailed

    var userMessage: String {
        switch self {
        case .notSignedIn: ShpindexSyncCoordinator.reLoginMessage
        case .invalidBook: "The server returned invalid EPUB information."
        case .incompleteDownload: "The download was interrupted. Retry to continue."
        case .checksumMismatch: "The downloaded file failed verification. Retry to download a fresh copy."
        case .importFailed: "The EPUB could not be added to this phone."
        }
    }

    static func message(for error: Error) -> String {
        if let error = error as? Self { return error.userMessage }
        if let error = error as? ImportError { return error.userMessage }
        return ShpindexAccountError.message(for: error)
    }
}

@MainActor
final class ShpindexLibraryClient {
    struct Problem: Decodable {
        let code: String
    }

    private struct CachedCover: Codable {
        let etag: String?
        let data: Data
    }

    private static let logger = TailLogger(subsystem: "com.elialbert.shpindle", category: "ShpindexLibrary")

    let sync: ShpindexSyncCoordinator
    let session: UUID
    let cacheRoot: URL?
    private let account: ShpindexAccount?

    init(sync: ShpindexSyncCoordinator, cacheRoot: URL? = nil) {
        self.sync = sync
        session = sync.librarySession
        account = sync.libraryAccount
        self.cacheRoot = cacheRoot
    }

    func list(search: String, sort: ShpindexLibrarySort, pageToken: String? = nil) async throws -> ShpindexLibraryPage {
        var query = [
            URLQueryItem(name: "sort", value: sort.rawValue),
            URLQueryItem(name: "removed", value: "false"),
            URLQueryItem(name: "limit", value: "50")
        ]
        if !search.isEmpty { query.append(URLQueryItem(name: "q", value: search)) }
        if let pageToken { query.append(URLQueryItem(name: "page_token", value: pageToken)) }
        let response = try await sync.readLibrary(session: session, path: "/v1/books", query: query)
        guard response.statusCode == 200 else { throw response.failure(message: "") }
        do {
            return try JSONDecoder().decode(ShpindexLibraryPage.self, from: response.body)
        } catch {
            Self.logger.error("Could not decode the Shpindex library page")
            throw ShpindexAccountError.invalidResponse
        }
    }

    /// One book from GET /v1/books/{id}; nil when the server no longer has it.
    func book(id: UUID) async throws -> ShpindexLibraryBook? {
        let response = try await sync.readLibrary(session: session, path: "/v1/books/\(id.uuidString.lowercased())", query: [])
        if response.statusCode == 404 || response.statusCode == 410 { return nil }
        guard response.statusCode == 200 else { throw response.failure(message: "") }
        do {
            return try JSONDecoder().decode(ShpindexLibraryBook.self, from: response.body)
        } catch {
            Self.logger.error("Could not decode a Shpindex library book")
            throw ShpindexAccountError.invalidResponse
        }
    }

    func cachedCover(for book: ShpindexLibraryBook) -> Data? {
        readCover(for: book)?.data
    }

    func cover(for book: ShpindexLibraryBook) async throws -> Data? {
        try checkSession()
        guard book.coverURL != nil else { return nil }
        let cached = readCover(for: book)
        var headers = ["Accept": "image/*"]
        if let tag = cached?.etag { headers["If-None-Match"] = tag }
        let response = try await sync.readLibrary(session: session, path: book.path + "/cover", headers: headers)
        switch response.statusCode {
        case 200:
            let entry = CachedCover(etag: response.header("ETag"), data: response.body)
            do {
                let url = try directory(named: "Covers").appending(path: book.bookID)
                try PropertyListEncoder().encode(entry).write(to: url, options: .atomic)
            } catch {
                Self.logger.error("Could not cache a Shpindex cover")
            }
            return entry.data
        case 304:
            return cached?.data
        case 404:
            if let problem = try? JSONDecoder().decode(Problem.self, from: response.body), problem.code == "no_cover" {
                do {
                    try removeIfPresent(directory(named: "Covers").appending(path: book.bookID))
                } catch {
                    Self.logger.error("Could not remove a stale Shpindex cover")
                }
                return nil
            }
            fallthrough
        default:
            throw response.failure(message: "")
        }
    }

    private func readCover(for book: ShpindexLibraryBook) -> CachedCover? {
        guard sync.librarySession == session, sync.libraryAccount != nil, book.coverURL != nil else { return nil }
        do {
            let url = try directory(named: "Covers").appending(path: book.bookID)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return try PropertyListDecoder().decode(CachedCover.self, from: Data(contentsOf: url))
        } catch {
            Self.logger.error("Could not read a cached Shpindex cover")
            return nil
        }
    }

    func checkSession() throws {
        try sync.checkLibrarySession(session)
    }

    /// Links a book that was just imported, with the sha256 of the file on disk (task 0122).
    /// A file that does not hash to what the server record says is not linked. Returns the hash.
    @discardableResult
    func linkImported(_ book: ShpindexLibraryBook, to local: LibraryBookItem, store: PersistenceActor) async throws -> String {
        try checkSession()
        let hash = try await ContentHasher.hash(fileAt: local.resolvedFileURL)
        guard let expected = book.file?.validatedFingerprint, hash.sha256Hex == expected.contentSHA256,
              hash.byteCount == expected.fileByteCount else { throw ShpindexLibraryError.checksumMismatch }
        try await link(book, to: local, store: store, fileSHA256: hash.sha256Hex)
        return hash.sha256Hex
    }

    func link(
        _ book: ShpindexLibraryBook, to local: LibraryBookItem, store: PersistenceActor, fileSHA256: String? = nil
    ) async throws {
        try checkSession()
        guard let account, let fingerprint = book.file?.validatedFingerprint,
              fingerprint.canonicalKey == local.fingerprintKey else { throw ShpindexLibraryError.invalidBook }
        try await store.linkShpindexLibraryBook(
            book, fingerprint: fingerprint, accountKey: account.tokenKey, fileSHA256: fileSHA256
        )
        try checkSession()
    }

    func directory(named name: String) throws -> URL {
        guard let account else { throw ShpindexLibraryError.notSignedIn }
        let scope = SHA256.hash(data: Data(account.tokenKey.utf8)).map { String(format: "%02x", $0) }.joined()
        let root = try cacheRoot ?? FileManager.default.url(
            for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ).appending(path: "ShpindexLibrary", directoryHint: .isDirectory)
        let directory = root.appending(path: scope).appending(path: name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    func removeIfPresent(_ url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}
