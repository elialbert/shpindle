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

    /// Nil when the app has no Shpindex coordinator (then every import is refused).
    let sync: ShpindexSyncCoordinator?

    private static let logger = Logger(subsystem: "com.vreader.app", category: "ShpindexUpload")

    /// Uploads `url` and returns the message for the user. Throws `ImportError`
    /// (or `CancellationError`).
    func upload(_ url: URL) async throws -> String {
        guard url.isFileURL, let sync, sync.libraryAccount != nil else {
            throw ImportError.kindleNeedsShpindex
        }
        let session = sync.librarySession
        let accessGranted = url.startAccessingSecurityScopedResource()
        defer { if accessGranted { url.stopAccessingSecurityScopedResource() } }

        let fingerprint = try await Self.fingerprint(of: url)
        var upload = ShpindexBookUpload { method, path, headers, body in
            try await sync.sendLibrary(session: session, method: method, path: path, headers: headers, body: body)
        }
        upload.serverConverts = true
        do {
            _ = try await upload.run(
                file: url, fingerprint: fingerprint, filename: url.lastPathComponent,
                resume: nil, onSession: { _ in }
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            Self.logger.error("Kindle upload failed: \(String(describing: error), privacy: .private)")
            throw Self.importError(for: error)
        }
        return Self.sentMessage
    }

    private static func fingerprint(of url: URL) async throws -> DocumentFingerprint {
        let hash = try await ContentHasher.hash(fileAt: url)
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
