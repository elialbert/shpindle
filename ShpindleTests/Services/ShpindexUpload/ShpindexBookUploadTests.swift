// Purpose: Protocol tests for the resumable single-book upload (task 0029,
// sync-protocol.md §10.2): chunking, resume, offset mismatch, expiry, dedupe,
// and permanent rejections.

import CryptoKit
import Foundation
import Testing
@testable import Shpindle

@Suite("ShpindexBookUpload")
@MainActor
struct ShpindexBookUploadTests {
    @Test func dedupedFileReturnsServerBookWithoutSendingBytes() async throws {
        let server = UploadServer(file: Data("0123456789".utf8))
        server.exists = true
        let book = try await server.upload()
        #expect(book.bookID == UploadServer.bookID)
        #expect(server.calls.map(\.method) == ["POST"])
    }

    @Test func sendsFileInBoundedChunksAtIncreasingOffsets() async throws {
        let server = UploadServer(file: Data("0123456789".utf8))
        _ = try await server.upload(maxChunk: 4)
        let patches = server.calls.filter { $0.method == "PATCH" }
        #expect(patches.map(\.offset) == ["0", "4", "8"])
        #expect(patches.map(\.size) == [4, 4, 2])
        #expect(patches.allSatisfy { $0.contentType == "application/offset+octet-stream" })
        #expect(server.received == server.file)
        #expect(server.sessions == ["u-1"])
    }

    @Test func serverChunkSizeOnlyLowersTheMemoryBound() async throws {
        let server = UploadServer(file: Data("0123456789".utf8))
        server.chunkSize = 3
        _ = try await server.upload(maxChunk: 4)
        #expect(server.calls.filter { $0.method == "PATCH" }.map(\.size) == [3, 3, 3, 1])

        let large = UploadServer(file: Data("0123456789".utf8))
        large.chunkSize = 8_388_608
        _ = try await large.upload(maxChunk: 4)
        #expect(large.calls.filter { $0.method == "PATCH" }.map(\.size).max() == 4)
    }

    @Test func resumesStoredSessionFromServerOffset() async throws {
        let server = UploadServer(file: Data("0123456789".utf8))
        server.session = "u-old"
        server.received = Data("012345".utf8)
        _ = try await server.upload(resume: .init(id: "u-old", chunkSize: 4), maxChunk: 4)
        #expect(server.calls.map(\.method) == ["HEAD", "PATCH"])
        #expect(server.calls.filter { $0.method == "PATCH" }.map(\.offset) == ["6"])
        #expect(server.received == server.file)
    }

    @Test func expiredSessionStartsOver() async throws {
        let server = UploadServer(file: Data("0123456789".utf8))
        _ = try await server.upload(resume: .init(id: "u-gone", chunkSize: 8), maxChunk: 8)
        #expect(server.calls.map(\.method) == ["HEAD", "POST", "PATCH", "PATCH"])
        #expect(server.sessions == [nil, "u-1"])
    }

    @Test func offsetMismatchContinuesFromServerOffset() async throws {
        let server = UploadServer(file: Data("0123456789".utf8))
        server.mismatchOnce = 2
        _ = try await server.upload(maxChunk: 4)
        let offsets = server.calls.filter { $0.method == "PATCH" }.map(\.offset)
        #expect(offsets == ["0", "4", "4", "8"])
        #expect(server.received == server.file)
    }

    @Test func stuckOffsetMismatchStopsAfterACap() async throws {
        let server = UploadServer(file: Data("0123456789".utf8))
        server.alwaysMismatch = true
        await #expect(throws: ShpindexUploadError.invalidResponse) { try await server.upload(maxChunk: 4) }
        #expect(server.calls.filter { $0.method == "PATCH" }.count == ShpindexBookUpload.maxMismatches)
    }

    @Test func rewindingServerCannotSpinTheUpload() async throws {
        let server = UploadServer(file: Data("0123456789".utf8))
        server.rewind = true
        await #expect(throws: ShpindexUploadError.invalidResponse) { try await server.upload(maxChunk: 4) }
        #expect(server.calls.filter { $0.method == "PATCH" }.count <= 2 * ShpindexBookUpload.maxMismatches + 1)
    }

    @Test func completeStoredSessionDedupesInsteadOfResuming() async throws {
        let server = UploadServer(file: Data("0123456789".utf8))
        server.session = "u-old"
        server.received = server.file
        server.exists = true
        let book = try await server.upload(resume: .init(id: "u-old", chunkSize: 4), maxChunk: 4)
        #expect(book.bookID == UploadServer.bookID)
        #expect(server.calls.map(\.method) == ["HEAD", "POST"])
        #expect(server.sessions == [nil])
    }

    @Test func mismatchAtFullSizeStartsOverOnce() async throws {
        let server = UploadServer(file: Data("0123456789".utf8))
        server.mismatchOnce = 1
        server.mismatchOffset = 10
        _ = try await server.upload(maxChunk: 4)
        #expect(Array(server.calls.map(\.method).prefix(3)) == ["POST", "PATCH", "POST"])
        #expect(server.sessions == ["u-1", nil, "u-2"])
        #expect(server.received == server.file)
    }

    @Test func resumeKeepsTheSessionsChunkSize() async throws {
        let server = UploadServer(file: Data("0123456789".utf8))
        server.session = "u-old"
        server.received = Data("0".utf8)
        _ = try await server.upload(resume: .init(id: "u-old", chunkSize: 3), maxChunk: 4)
        #expect(server.calls.filter { $0.method == "PATCH" }.map(\.size) == [3, 3, 3])
    }

    @Test func rejectionIsPermanent() async throws {
        let server = UploadServer(file: Data("0123456789".utf8))
        server.finalStatus = 422
        await #expect(throws: ShpindexUploadError.rejected(statusCode: 422, code: "checksum_mismatch")) {
            try await server.upload(maxChunk: 16)
        }
    }

    @Test func bookForOtherBytesIsNotAccepted() async throws {
        let server = UploadServer(file: Data("0123456789".utf8))
        server.exists = true
        server.bookSHA = String(repeating: "0", count: 64)
        await #expect(throws: ShpindexUploadError.invalidResponse) { try await server.upload() }
    }

    @Test func unsafeSessionIDNeverReachesThePath() async throws {
        let server = UploadServer(file: Data("0123456789".utf8))
        _ = try await server.upload(resume: .init(id: "../books/x", chunkSize: 16), maxChunk: 16)
        #expect(server.calls.allSatisfy { !$0.path.contains("..") })
        #expect(server.calls.first?.method == "POST")
        #expect(ShpindexBookUpload.isValidID("u-AZ_09"))
        #expect(!ShpindexBookUpload.isValidID("u/1"))
    }

    @Test func changedLocalFileIsRefusedBeforeAnyRequest() async throws {
        let server = UploadServer(file: Data("0123456789".utf8))
        try Data("short".utf8).write(to: server.url)
        await #expect(throws: ShpindexUploadError.localFileUnavailable) { try await server.upload() }
        #expect(server.calls.isEmpty)
    }
}

/// In-memory §10.2 server for one file.
@MainActor
final class UploadServer {
    struct Call {
        let method: String
        let path: String
        let offset: String?
        let contentType: String?
        let size: Int
    }

    static let bookID = "4f5a9d2e-6a0b-4cf1-9a47-1c2b3d4e5f60"
    let file: Data
    let url: URL
    let fingerprint: DocumentFingerprint
    var calls: [Call] = []
    var sessions: [String?] = []
    var exists = false
    var chunkSize = 0
    var session: String?
    var received = Data()
    var mismatchOnce: Int?
    /// The `Upload-Offset` a `mismatchOnce` 409 reports; defaults to the bytes received.
    var mismatchOffset: Int?
    /// Every PATCH answers 409 at offset 0 (a stuck server).
    var alwaysMismatch = false
    /// Every PATCH after an accepted one answers 409 at offset 0 and drops the bytes.
    var rewind = false
    /// Replaces the POST answer (e.g. a captive portal's HTML page).
    var postOverride: ShpindexHTTPResponse?
    var finalStatus = 201
    var bookSHA: String?
    var failStatus: Int?
    private var nextID = 0

    init(file: Data) {
        self.file = file
        let sha = SHA256.hash(data: file).map { String(format: "%02x", $0) }.joined()
        fingerprint = DocumentFingerprint.validated(contentSHA256: sha, fileByteCount: Int64(file.count), format: .epub)!
        url = FileManager.default.temporaryDirectory.appending(path: "upload-\(UUID().uuidString).epub")
        FileManager.default.createFile(atPath: url.path, contents: file)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    func upload(resume: ShpindexUploadSession? = nil, maxChunk: Int = 8) async throws -> ShpindexLibraryBook {
        let client = ShpindexBookUpload(send: { [self] in respond($0, $1, $2, $3) }, maxChunkSize: maxChunk)
        return try await client.run(
            file: url, fingerprint: fingerprint, filename: "Book.epub", resume: resume,
            onSession: { self.sessions.append($0?.id) }
        )
    }

    var bookJSON: String {
        let sha = bookSHA ?? fingerprint.contentSHA256
        return #"{"book":{"id":"\#(Self.bookID)","rev":1,"title":"Book","authors":[],"file":{"sha256":"\#(sha)","size":\#(file.count),"fingerprint":"epub:\#(sha):\#(file.count)"}},"deduplicated":false}"#
    }

    func respond(_ method: String, _ path: String, _ headers: [String: String], _ body: Data?) -> ShpindexHTTPResponse {
        calls.append(.init(method: method, path: path, offset: headers["Upload-Offset"],
                           contentType: headers["Content-Type"], size: body?.count ?? 0))
        if let failStatus { return .init(statusCode: failStatus) }
        switch method {
        case "POST":
            if let postOverride { return postOverride }
            if exists { return .init(statusCode: 200, body: Data(#"{"status":"exists",\#(bookJSON.dropFirst())"#.utf8)) }
            nextID += 1
            session = "u-\(nextID)"
            received = Data()
            return .init(statusCode: 201, body: Data(#"{"id":"\#(session!)","offset":0,"expires_at":"2026-12-07T00:00:00Z","chunk_size":\#(chunkSize)}"#.utf8))
        case "HEAD":
            guard path == "/v1/uploads/\(session ?? "-")" else { return .init(statusCode: 404) }
            return .init(statusCode: 204, headers: ["Upload-Offset": "\(received.count)"])
        default:
            if alwaysMismatch { return .init(statusCode: 409, headers: ["Upload-Offset": "0"]) }
            if rewind, !received.isEmpty {
                received = Data()
                return .init(statusCode: 409, headers: ["Upload-Offset": "0"])
            }
            if let mismatch = mismatchOnce, calls.filter({ $0.method == "PATCH" }).count == mismatch {
                mismatchOnce = nil
                return .init(statusCode: 409, headers: ["Upload-Offset": "\(mismatchOffset ?? received.count)"])
            }
            guard headers["Upload-Offset"] == "\(received.count)", let body else { return .init(statusCode: 409) }
            received += body
            if received.count < file.count {
                return .init(statusCode: 204, headers: ["Upload-Offset": "\(received.count)"])
            }
            if finalStatus == 422 { return .init(statusCode: 422, body: Data(#"{"code":"checksum_mismatch"}"#.utf8)) }
            return .init(statusCode: finalStatus, body: Data(bookJSON.utf8))
        }
    }
}
