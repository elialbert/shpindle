// Purpose: Uploads one local book (EPUB, or Kindle for server conversion) with the resumable protocol of
// sync-protocol.md §10.2 (POST /v1/uploads, HEAD, chunked PATCH). Reads the
// file one bounded chunk at a time, so memory never holds the whole book.
//
// @coordinates-with: ShpindexBookUploader.swift, ShpindexSyncCoordinator.swift

import Foundation
import OSLog

enum ShpindexUploadError: Error, Equatable {
    /// The server will never accept these bytes (`413`, `415`, `422`, `403`).
    case rejected(statusCode: Int, code: String?)
    /// The sandbox copy is missing or no longer matches its fingerprint.
    case localFileUnavailable
    /// The server's answer broke the protocol (bad id, offset or book). Retried with backoff.
    case invalidResponse

    var userMessage: String {
        switch self {
        case .rejected: "Shpindex could not accept this book."
        case .localFileUnavailable: "This book's file is missing on this phone."
        case .invalidResponse: "Shpindex returned an unexpected answer while uploading."
        }
    }
}

@MainActor
struct ShpindexBookUpload {
    /// Sends one request to the signed-in account's server: (method, path, headers, body).
    typealias Send = (String, String, [String: String], Data?) async throws -> ShpindexHTTPResponse

    /// Hard memory bound per request body; the server's `chunk_size` can only lower it.
    static let maxChunkSize = 8 * 1024 * 1024

    let send: Send
    var maxChunkSize = Self.maxChunkSize
    /// True for Kindle input: the server answers with its converted EPUB (§10.1),
    /// whose fingerprint is not the uploaded file's.
    var serverConverts = false

    private struct Created: Decodable {
        let id: String
        let offset: Int64
        let chunkSize: Int?

        private enum CodingKeys: String, CodingKey {
            case id, offset
            case chunkSize = "chunk_size"
        }
    }

    private struct BookEnvelope: Decodable {
        let book: ShpindexLibraryBook
    }

    private struct Problem: Decodable {
        let code: String?
    }

    /// 409s in a row (no forward progress) before the attempt is given up and retried later.
    static let maxMismatches = 3

    /// Uploads `file`, resuming `resume` if the server still has it. `onSession`
    /// receives each new session (or nil once one is gone) so the caller can persist it.
    func run(
        file: URL, fingerprint: DocumentFingerprint, filename: String, resume: ShpindexUploadSession?,
        onSession: (ShpindexUploadSession?) -> Void
    ) async throws -> ShpindexLibraryBook {
        let reader = try ChunkReader(url: file, size: fingerprint.fileByteCount)
        var session: (id: String, offset: Int64, chunk: Int)?
        if let resume, Self.isValidID(resume.id),
           let offset = try await currentOffset(resume.id, size: reader.size), offset < reader.size {
            session = (resume.id, offset, chunk(resume.chunkSize))
        } else if resume != nil {
            // Gone, or every byte already arrived (the final answer was lost): POST again,
            // which returns the finished book as `exists`.
            onSession(nil)
        }
        var restarted = false
        var mismatches = 0
        var highWater: Int64 = 0
        while true {
            try Task.checkCancellation()
            guard let current = session else {
                switch try await create(fingerprint: fingerprint, filename: filename) {
                case .exists(let book):
                    return try verified(book, fingerprint)
                case .created(let created):
                    onSession(created)
                    session = (created.id, 0, created.chunkSize)
                }
                continue
            }
            switch try await patch(current, reader: reader) {
            case .advanced(let offset):
                // Only new bytes reset the count, so a server that keeps rewinding cannot spin us.
                if offset > highWater {
                    highWater = offset
                    mismatches = 0
                }
                session?.offset = offset
            case .mismatch(let offset):
                mismatches += 1
                guard mismatches < Self.maxMismatches else { throw ShpindexUploadError.invalidResponse }
                session?.offset = offset
            case .finished(let book):
                return try verified(book, fingerprint)
            case .expired:
                // Idle sessions expire after 24 h, and a session holding every byte is
                // finished: start once more with POST.
                guard !restarted else { throw ShpindexUploadError.invalidResponse }
                restarted = true
                onSession(nil)
                session = nil
            }
        }
    }

    private enum Start {
        case exists(ShpindexLibraryBook)
        case created(ShpindexUploadSession)
    }

    /// The request size: the server's `chunk_size` when it gave one, never above the memory bound.
    private func chunk(_ serverChunk: Int?) -> Int {
        min(maxChunkSize, serverChunk.flatMap { $0 > 0 ? $0 : nil } ?? maxChunkSize)
    }

    private func create(fingerprint: DocumentFingerprint, filename: String) async throws -> Start {
        let body = try JSONSerialization.data(withJSONObject: [
            "sha256": fingerprint.contentSHA256, "size": fingerprint.fileByteCount, "filename": filename
        ] as [String: Any])
        let response = try await send("POST", "/v1/uploads", [:], body)
        switch response.statusCode {
        case 200:
            return .exists(try decode(BookEnvelope.self, response.body).book)
        case 201:
            let created = try decode(Created.self, response.body)
            // A new session starts empty; anything else is not a session this client can drive.
            guard Self.isValidID(created.id), created.offset == 0 else {
                throw ShpindexUploadError.invalidResponse
            }
            return .created(.init(id: created.id, chunkSize: chunk(created.chunkSize)))
        default:
            throw failure(response)
        }
    }

    /// `HEAD /v1/uploads/{id}`; nil when the session no longer exists.
    private func currentOffset(_ id: String, size: Int64) async throws -> Int64? {
        let response = try await send("HEAD", "/v1/uploads/\(id)", [:], nil)
        switch response.statusCode {
        case 200, 204:
            guard let offset = Self.offset(response, size: size) else { throw ShpindexUploadError.invalidResponse }
            return offset
        case 404:
            return nil
        default:
            throw failure(response)
        }
    }

    private enum Step {
        case advanced(Int64)
        /// `409`: continue from the server's offset (counted, so a stuck server cannot spin us).
        case mismatch(Int64)
        case finished(ShpindexLibraryBook)
        case expired
    }

    private func patch(_ session: (id: String, offset: Int64, chunk: Int), reader: ChunkReader) async throws -> Step {
        let chunk = try await reader.read(at: session.offset, count: session.chunk)
        let end = session.offset + Int64(chunk.count)
        let headers = [
            "Upload-Offset": String(session.offset),
            "Content-Type": "application/offset+octet-stream"
        ]
        let response = try await send("PATCH", "/v1/uploads/\(session.id)", headers, chunk)
        switch response.statusCode {
        case 204:
            guard let offset = Self.offset(response, size: reader.size), offset == end, offset < reader.size else {
                throw ShpindexUploadError.invalidResponse
            }
            return .advanced(offset)
        case 200, 201:
            guard end == reader.size else { throw ShpindexUploadError.invalidResponse }
            return .finished(try decode(BookEnvelope.self, response.body).book)
        case 409:
            // `upload_offset_mismatch`: continue from the server's offset.
            var offset = Self.offset(response, size: reader.size)
            if offset == nil { offset = try await currentOffset(session.id, size: reader.size) }
            // Gone, or holding every byte (the final answer was lost): start over with POST.
            guard let offset, offset < reader.size else { return .expired }
            return .mismatch(offset)
        case 404:
            return .expired
        default:
            throw failure(response)
        }
    }

    private func verified(_ book: ShpindexLibraryBook, _ fingerprint: DocumentFingerprint) throws -> ShpindexLibraryBook {
        guard let answered = book.file?.validatedFingerprint,
              serverConverts || answered.canonicalKey == fingerprint.canonicalKey else {
            throw ShpindexUploadError.invalidResponse
        }
        return book
    }

    private func decode<Value: Decodable>(_ type: Value.Type, _ data: Data) throws -> Value {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw ShpindexUploadError.invalidResponse
        }
    }

    private func failure(_ response: ShpindexHTTPResponse) -> Error {
        switch response.statusCode {
        case 403, 413, 415, 422:
            // The problem code is informational only; a body without one is still a rejection.
            let code: String?
            do {
                code = try JSONDecoder().decode(Problem.self, from: response.body).code
            } catch {
                code = nil
            }
            return ShpindexUploadError.rejected(statusCode: response.statusCode, code: code)
        default:
            return response.failure(message: "")
        }
    }

    private static func offset(_ response: ShpindexHTTPResponse, size: Int64) -> Int64? {
        guard let raw = response.header("Upload-Offset"),
              let value = Int64(raw.trimmingCharacters(in: .whitespaces)), (0...size).contains(value) else { return nil }
        return value
    }

    /// Server ids go into a URL path, so only plain token characters are accepted.
    static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 128 && id.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" || $0 == "_"
        }
    }
}

/// Reads bounded slices of the sandbox copy, off the main actor; checks its length
/// against the fingerprint.
private actor ChunkReader {
    let size: Int64
    private let handle: FileHandle

    init(url: URL, size: Int64) throws {
        do {
            handle = try FileHandle(forReadingFrom: url)
            let length = try handle.seekToEnd()
            guard size > 0, length == UInt64(size) else { throw ShpindexUploadError.localFileUnavailable }
        } catch let error as ShpindexUploadError {
            throw error
        } catch {
            throw ShpindexUploadError.localFileUnavailable
        }
        self.size = size
    }

    deinit {
        do {
            try handle.close()
        } catch {
            TailLogger(subsystem: "com.elialbert.shpindle", category: "ShpindexUpload")
                .error("Closing upload file failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    func read(at offset: Int64, count: Int) throws -> Data {
        let length = Int(min(Int64(count), size - offset))
        guard length > 0 else { throw ShpindexUploadError.invalidResponse }
        try handle.seek(toOffset: UInt64(offset))
        guard let data = try handle.read(upToCount: length), data.count == length else {
            throw ShpindexUploadError.localFileUnavailable
        }
        return data
    }
}
