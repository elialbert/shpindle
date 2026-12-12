// Purpose: Structured domain errors for the book import pipeline.
// Each case maps to a user-facing message via the `userMessage` computed property.
//
// @coordinates-with: BookImporter.swift, ImportJobQueue.swift

import Foundation

/// Structured errors for the import pipeline.
enum ImportError: Error, Equatable, Sendable {
    /// File format is not supported for import.
    case unsupportedFormat(String)

    /// TXT file appears to be a binary file masquerading as text.
    case binaryMasquerade

    /// File could not be read (missing, permissions, etc.).
    case fileNotReadable(String)

    /// SHA-256 hash computation failed.
    case hashComputationFailed(String)

    /// A book with the same fingerprint already exists in the library.
    /// Note: V1 importer returns `ImportResult(isDuplicate: true)` instead of throwing this.
    /// Reserved for future use by external callers or strict-mode import.
    case duplicateBook(fingerprintKey: String)

    /// Atomic copy to sandbox failed.
    case sandboxCopyFailed(String)

    /// TXT encoding could not be detected.
    case encodingDetectionFailed

    /// Import was cancelled by the user.
    case cancelled

    /// Security-scoped resource access was denied.
    case securityScopeAccessDenied

    /// Book not found in persistence for the given key.
    case bookNotFound(String)

    /// Persistence operation failed during import.
    case persistenceFailed

    /// Kindle files are converted by Shpindex, and nobody is signed in (task 0033).
    case kindleNeedsShpindex

    /// Shpindex refused the Kindle file (DRM, damaged, too large, not a Kindle book).
    case kindleRejected

    /// No answer in time; the server may still be converting.
    case kindleUploadTimedOut

    /// Any other failure while sending a Kindle file to Shpindex.
    case kindleUploadFailed

    /// Shown when importing a Kindle file signed out, and for old Kindle library entries.
    static let kindleNeedsShpindexMessage =
        "Kindle files need Shpindex. Sign in to Shpindex and import the file again to get it as an EPUB."

    /// User-facing error message suitable for display in UI.
    /// Keeps messages generic to avoid leaking system/path details.
    var userMessage: String {
        switch self {
        case .unsupportedFormat(let ext):
            let displayExt = ext.isEmpty ? "unknown" : ext
            return "The file format \"\(displayExt)\" is not supported."
        case .binaryMasquerade:
            return "This file appears to be a binary file, not a text document."
        case .fileNotReadable:
            return "The file could not be read. It may be missing or inaccessible."
        case .hashComputationFailed:
            return "Could not verify file integrity."
        case .duplicateBook:
            return "This book is already in your library."
        case .sandboxCopyFailed:
            return "Could not save the file to the library."
        case .encodingDetectionFailed:
            return "Could not detect the text file encoding."
        case .cancelled:
            return "Import was cancelled."
        case .securityScopeAccessDenied:
            return "Permission to access this file was denied."
        case .bookNotFound:
            return "The book could not be found in the library."
        case .persistenceFailed:
            return "Could not save the book to the library."
        case .kindleNeedsShpindex:
            return Self.kindleNeedsShpindexMessage
        case .kindleRejected:
            return "Shpindex could not convert this Kindle book. It may be DRM-protected, damaged or too large."
        case .kindleUploadTimedOut:
            return "Shpindex is taking a while. Check your Shpindex library in a few minutes, or import the file again."
        case .kindleUploadFailed:
            return "Could not send this Kindle book to Shpindex. Check your connection and try again."
        }
    }

    /// Diagnostic message with technical details for internal logging.
    var diagnosticMessage: String {
        switch self {
        case .fileNotReadable(let reason):
            return "fileNotReadable: \(reason)"
        case .hashComputationFailed(let reason):
            return "hashComputationFailed: \(reason)"
        case .sandboxCopyFailed(let reason):
            return "sandboxCopyFailed: \(reason)"
        case .bookNotFound(let key):
            return "bookNotFound: \(key)"
        case .persistenceFailed:
            return "persistenceFailed"
        default:
            return userMessage
        }
    }
}
