// Purpose: Uploads one local EPUB with the resumable protocol of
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
    /// The server's answer broke the protocol (bad id, offset or book).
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

    /// Uploads `file`, resuming `uploadID` if the server still has it. `onSession`
    /// receives each new session id (or nil once one is gone) so the caller can persist it.
    func run(
        file: URL, fingerprint: DocumentFingerprint, filename: String, uploadID: String?,
        onSession: (String?) -> Void
    ) async throws -> ShpindexLibraryBook {
        let reader = try ChunkReader(url: file, size: fingerprint.fileByteCount)
        var session: (id: String, offset: Int64, chunk: Int)?
        if let uploadID, Self.isValidID(uploadID), let offset = try await currentOffset(uploadID, size: reader.size) {
            session = (uploadID, offset, maxChunkSize)
        } else if uploadID != nil {
            onSession(nil)
        }
        var restarted = false
        while true {
            try Task.checkCancellation()
            guard let current = session else {
                switch try await create(fingerprint: fingerprint, filename: filename) {
                case .exists(let book):
                    return try verified(book, fingerprint)
                case .created(let id, let offset, let chunk):
                    onSession(id)
                    session = (id, offset, chunk)
                }
                continue
            }
            switch try await patch(current, reader: reader) {
            case .advanced(let offset):
                session?.offset = offset
            case .finished(let book):
                return try verified(book, fingerprint)
            case .expired:
                // Idle sessions expire after 24 h; start once more from zero.
                guard !restarted else { throw ShpindexUploadError.invalidResponse }
                restarted = true
                onSession(nil)
                session = nil
            }
        }
    }

    private enum Start {
        case exists(ShpindexLibraryBook)
        case created(String, Int64, Int)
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
            guard Self.isValidID(created.id), (0...fingerprint.fileByteCount).contains(created.offset) else {
                throw ShpindexUploadError.invalidResponse
            }
            let chunk = min(maxChunkSize, created.chunkSize.flatMap { $0 > 0 ? $0 : nil } ?? maxChunkSize)
            return .created(created.id, created.offset, chunk)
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
        case finished(ShpindexLibraryBook)
        case expired
    }

    private func patch(_ session: (id: String, offset: Int64, chunk: Int), reader: ChunkReader) async throws -> Step {
        let chunk = try reader.read(at: session.offset, count: session.chunk)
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
            if let offset = Self.offset(response, size: reader.size) { return .advanced(offset) }
            guard let offset = try await currentOffset(session.id, size: reader.size) else { return .expired }
            return .advanced(offset)
        case 404:
            return .expired
        default:
            throw failure(response)
        }
    }

    private func verified(_ book: ShpindexLibraryBook, _ fingerprint: DocumentFingerprint) throws -> ShpindexLibraryBook {
        guard book.file.validatedFingerprint?.canonicalKey == fingerprint.canonicalKey else {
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

/// Reads bounded slices of the sandbox copy; checks its length against the fingerprint.
private final class ChunkReader {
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
            Logger(subsystem: "com.vreader.app", category: "ShpindexUpload")
                .error("Closing upload file failed: \(error.localizedDescription, privacy: .public)")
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
