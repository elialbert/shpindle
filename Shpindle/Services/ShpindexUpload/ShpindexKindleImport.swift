// Purpose: Kindle files (.mobi/.azw/.azw3/.prc) are not read on the phone
// (task 0033). Signed in, the file goes to Shpindex through the 0029 resumable
// upload and the server converts it to EPUB; signed out, the import is refused.
// No library row is created: the EPUB is downloaded from the Shpindex library.
//
// @coordinates-with: ShpindexBookUpload.swift, ShpindexSyncCoordinator.swift,
//   LibraryViewModel.swift, ImportError.swift

import Foundation
import OSLog

@MainActor
struct ShpindexKindleImport {
    static let sentMessage =
        "Sent to Shpindex. It appears as an EPUB in your Shpindex library once the server converts it; download it from there."

    /// The protocol's `limits.max_upload_mb` default; larger files are never read or sent.
    static let maxBytes: Int64 = 200 * 1024 * 1024

    /// Nil when the app has no Shpindex coordinator (then every import is refused).
    let sync: ShpindexSyncCoordinator?
    var maxBytes = Self.maxBytes
    /// Lets tests suspend an import just before the file is hashed.
    var willHash: @MainActor () async -> Void = {}

    private static let logger = TailLogger(subsystem: "com.elialbert.shpindle", category: "ShpindexUpload")

    /// Uploads `url` and returns the message for the user. Throws `ImportError`
    /// (or `CancellationError`).
    func upload(_ url: URL) async throws -> String {
        guard url.isFileURL, let sync, sync.libraryAccount != nil else {
            throw ImportError.kindleNeedsShpindex
        }
        let session = sync.librarySession
        let accessGranted = url.startAccessingSecurityScopedResource()
        defer { if accessGranted { url.stopAccessingSecurityScopedResource() } }

        do {
            // Hashing is registered too, so that sign-out cancels the whole import.
            try await sync.runUpload {
                do {
                    await willHash()
                    let fingerprint = try await Self.fingerprint(of: url, maxBytes: maxBytes)
                    var upload = ShpindexBookUpload { method, path, headers, body in
                        try await sync.sendLibrary(
                            session: session, method: method, path: path, headers: headers, body: body
                        )
                    }
                    upload.serverConverts = true
                    _ = try await upload.run(
                        file: url, fingerprint: fingerprint, filename: url.lastPathComponent,
                        resume: nil, onSession: { _ in }
                    )
                } catch ShpindexSyncError.unauthorized {
                    // This upload's own 401. It also cancels this task, so it is matched first.
                    throw ImportError.kindleNeedsShpindex
                } catch let error where Task.isCancelled || Self.isCancellation(error) {
                    throw CancellationError()
                }
            }
        } catch let error as ImportError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            Self.logger.error("Kindle upload failed: \(String(describing: error), privacy: .private)")
            throw Self.importError(for: error)
        }
        return Self.sentMessage
    }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
            || (error as? ImportError) == .cancelled
    }

    private static func fingerprint(of url: URL, maxBytes: Int64) async throws -> DocumentFingerprint {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true, let size = values?.fileSize else {
            throw ImportError.fileNotReadable("Not a regular Kindle file")
        }
        guard Int64(size) <= maxBytes else { throw ImportError.kindleRejected }
        let hash: HashResult
        do {
            // The file can grow after the size check, so reading is bounded too.
            hash = try await ContentHasher.hash(fileAt: url, maxBytes: maxBytes)
        } catch is ContentHasher.TooLarge {
            throw ImportError.kindleRejected
        }
        guard let fingerprint = DocumentFingerprint.validated(
            contentSHA256: hash.sha256Hex, fileByteCount: hash.byteCount, format: .azw3
        ), fingerprint.fileByteCount > 0 else {
            throw ImportError.fileNotReadable("Empty or unhashable Kindle file")
        }
        return fingerprint
    }

    private static func importError(for error: Error) -> ImportError {
        switch error {
        case ShpindexUploadError.rejected:
            .kindleRejected
        case let error as URLError where error.code == .timedOut:
            // The server may still be converting; sending the file again is deduplicated.
            .kindleUploadTimedOut
        default:
            .kindleUploadFailed
        }
    }
}
