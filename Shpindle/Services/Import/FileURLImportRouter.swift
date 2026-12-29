// Purpose: Dispatches incoming `file://` URLs from iOS Share Sheet / "Open in"
// to the BookImporter. Used by ShpindleApp's production `.onOpenURL` handler
// (Feature #59 WI-2). Debug-bridge URLs (shpindle-debug://) are handled
// upstream by the App's existing scheme guard and never reach this router.
//
// Design:
//   - Depends on `any BookImporting` (not concrete BookImporter) so unit
//     tests can inject a mock and assert dispatch routing without touching
//     SwiftUI Scene plumbing.
//   - `reportUnknownExtension` is injected as a closure so the unsupported-
//     extension UX (alert / toast) lives in the App layer, not bundled into
//     the router. Tests inject a captured-call array.
//   - Security-scope handling is OWNED by BookImporter (it calls
//     `startAccessingSecurityScopedResource` internally at line 85 of
//     BookImporter.swift). The router does NOT re-scope; doing so would
//     double-balance the access counter.
//
// @coordinates-with: ShpindleApp.swift (onOpenURL wiring), BookImporting.swift
//   (the protocol surface), BookFormat.swift (isSupportedExtension)

import Foundation
import OSLog

@MainActor
final class FileURLImportRouter {
    private let bookImporter: any BookImporting
    private let importKindle: ((URL) async -> Void)?
    private let reportUnknownExtension: @MainActor (String) -> Void
    private let reportImportFailure: @MainActor (any Error) -> Void
    private let logger = TailLogger(subsystem: "com.elialbert.shpindle", category: "FileURLImportRouter")

    init(
        bookImporter: any BookImporting,
        importKindle: ((URL) async -> Void)? = nil,
        reportUnknownExtension: @escaping @MainActor (String) -> Void = { _ in },
        reportImportFailure: @escaping @MainActor (any Error) -> Void = { _ in }
    ) {
        self.bookImporter = bookImporter
        self.importKindle = importKindle
        self.reportUnknownExtension = reportUnknownExtension
        self.reportImportFailure = reportImportFailure
    }

    /// Dispatches an incoming URL. Returns true iff this router consumed it
    /// (either started an import or reported an unsupported extension to the
    /// user). Returns false for non-file URLs so the caller can fall through
    /// to any other handler (e.g., the Debug `shpindle-debug://` scheme — but
    /// in practice the App layer routes those first, so they never reach here).
    ///
    /// Discardable because the App-layer caller may not always need the result;
    /// the router's side effects (kicking off import or surfacing the alert)
    /// are the meaningful outcomes.
    @discardableResult
    func dispatch(_ url: URL) -> Bool {
        guard url.isFileURL else {
            logger.debug("Ignoring non-file URL scheme: \(url.scheme ?? "<nil>", privacy: .public)")
            return false
        }

        let pathExtension = url.pathExtension
        guard BookFormat.isSupportedExtension(pathExtension) else {
            logger.info("Unsupported extension '\(pathExtension, privacy: .public)' for incoming file URL; reporting to user")
            reportUnknownExtension(pathExtension)
            return true
        }

        // Kindle files go to the library's import, which uploads or refuses them
        // and tells the user which happened.
        if let importKindle, BookFormat.isKindleExtension(pathExtension) {
            Task { @MainActor in await importKindle(url) }
            return true
        }

        // Capture the URL by value before launching the Task — `url` is a
        // value type and Sendable, so this is safe.
        Task { @MainActor [bookImporter, logger, reportImportFailure] in
            do {
                let result = try await bookImporter.importFile(at: url, source: .shareSheet)
                logger.info("Imported \(result.title, privacy: .private(mask: .hash)) from incoming URL (duplicate=\(result.isDuplicate, privacy: .public))")
            } catch {
                if error is CancellationError { return }
                logger.error("Import failed for incoming URL: \(String(describing: error), privacy: .public)")
                reportImportFailure(error)
            }
        }
        return true
    }
}
