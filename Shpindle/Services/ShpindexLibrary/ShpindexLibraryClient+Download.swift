import Foundation
import OSLog

extension ShpindexLibraryClient {
    private static let downloadLog = TailLogger(subsystem: "com.elialbert.shpindle", category: "ShpindexDownload")

    /// Hands the verified EPUB to `use`, then removes it. If `use` throws, the file is kept for a retry.
    func withDownload<Result>(
        _ book: ShpindexLibraryBook,
        progress: @escaping (Double) -> Void,
        use: (URL) async throws -> Result
    ) async throws -> Result {
        let file = try await download(book, progress: progress)
        let result = try await use(file)
        do {
            try removeIfPresent(file)
        } catch {
            Self.downloadLog.error("Could not remove a temporary Shpindex EPUB")
        }
        return result
    }

    /// A file that fails sha256 verification is discarded and fetched once more from the start.
    func download(_ book: ShpindexLibraryBook, progress: @escaping (Double) -> Void) async throws -> URL {
        do {
            return try await downloadOnce(book, progress: progress)
        } catch ShpindexLibraryError.checksumMismatch {
            Self.downloadLog.error("A Shpindex EPUB failed verification; downloading it again")
            return try await downloadOnce(book, progress: progress)
        }
    }

    private func downloadOnce(_ book: ShpindexLibraryBook, progress: @escaping (Double) -> Void) async throws -> URL {
        try checkSession()
        guard let fingerprint = book.file?.validatedFingerprint else { throw ShpindexLibraryError.invalidBook }

        let url = try directory(named: "Downloads")
            .appending(path: "\(book.bookID)-\(fingerprint.contentSHA256).epub")

        let file = try PartialEPUB(url: url, size: fingerprint.fileByteCount)
        let etag = "\"sha256:\(fingerprint.contentSHA256)\""

        if file.offset < file.size {
            let offset = file.offset
            do {
                try await transfer(book, file: file, offset: offset, etag: etag, progress: progress)
            } catch ShpindexSyncError.httpError(statusCode: 416, message: _) where offset > 0 {
                try file.reset()
                try await transfer(book, file: file, offset: 0, etag: etag, progress: progress)
            }
        }
        guard file.offset == file.size else { throw ShpindexLibraryError.incompleteDownload }
        try file.close()
        progress(1)
        let hash = try await ContentHasher.hash(fileAt: url)
        try checkSession()
        guard hash.byteCount == fingerprint.fileByteCount, hash.sha256Hex == fingerprint.contentSHA256 else {
            try removeIfPresent(url)
            throw ShpindexLibraryError.checksumMismatch
        }
        return url
    }

    private func transfer(
        _ book: ShpindexLibraryBook, file: PartialEPUB, offset: Int64, etag: String,
        progress: @escaping (Double) -> Void
    ) async throws {
        var headers = ["Accept": "application/epub+zip", "Accept-Encoding": "identity"]
        if offset > 0 {
            headers["Range"] = "bytes=\(offset)-"
            headers["If-Range"] = etag
        }

        try await sync.receiveLibraryFile(session: session, path: book.path + "/file", headers: headers) { event in
            switch event {
            case .response(let response):
                guard response.statusCode == 200 || response.statusCode == 206 else {
                    throw response.failure(message: "")
                }
                guard response.header("ETag") == etag else {
                    try file.reset()
                    throw ShpindexLibraryError.invalidBook
                }
                // Untrusted size: never accept a body longer than the verified file.
                let expected = response.statusCode == 206 ? file.size - offset : file.size
                if let length = response.header("Content-Length").flatMap({ Int64($0.trimmingCharacters(in: .whitespaces)) }),
                   length < 0 || length > expected {
                    throw ShpindexSyncError.invalidHTTPResponse
                }
                if response.statusCode == 206 {
                    guard offset > 0, response.header("Content-Range") == "bytes \(offset)-\(file.size - 1)/\(file.size)" else {
                        throw ShpindexSyncError.invalidHTTPResponse
                    }
                } else {
                    // The server can ignore the range and return a full representation.
                    try file.reset()
                }
                progress(Double(file.offset) / Double(file.size))
            case .bytes(let data):
                try file.append(data)
                progress(Double(file.offset) / Double(file.size))
            }
        }
    }
}

@MainActor
private final class PartialEPUB {
    let size: Int64
    private(set) var offset: Int64
    private let handle: FileHandle
    private let url: URL
    private static var openFiles: Set<URL> = []

    init(url: URL, size: Int64) throws {
        guard !Self.openFiles.contains(url) else { throw ShpindexLibraryError.incompleteDownload }
        self.url = url
        self.size = size
        if !FileManager.default.fileExists(atPath: url.path) {
            try Data().write(to: url, options: .atomic)
        }
        handle = try FileHandle(forWritingTo: url)
        let length = try handle.seekToEnd()
        if length > UInt64(size) {
            try handle.truncate(atOffset: 0)
            try handle.seek(toOffset: 0)
            offset = 0
        } else {
            offset = Int64(length)
        }
        Self.openFiles.insert(url)
    }

    isolated deinit {
        Self.openFiles.remove(url)
    }

    func reset() throws {
        try handle.truncate(atOffset: 0)
        try handle.seek(toOffset: 0)
        offset = 0
    }

    func append(_ data: Data) throws {
        guard Int64(data.count) <= size - offset else {
            try reset()
            throw ShpindexSyncError.invalidHTTPResponse
        }
        try handle.write(contentsOf: data)
        offset += Int64(data.count)
    }

    func close() throws {
        try handle.close()
    }
}
