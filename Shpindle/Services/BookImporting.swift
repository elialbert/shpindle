// Purpose: Protocol for book import operations, enabling mock injection in tests.
// Separates the import interface from the concrete BookImporter implementation.
//
// @coordinates-with: BookImporter.swift, LibraryViewModel.swift

import Foundation

/// Protocol for book import operations.
protocol BookImporting: Sendable {
    /// Imports a file into the library.
    ///
    /// - Parameters:
    ///   - fileURL: URL to the file to import.
    ///   - source: How the file was provided (Files app, share sheet, etc.).
    ///   - titleOverride: Optional title that takes priority over the
    ///     extractor's filename-derived title (Shpindex downloads pass the
    ///     catalog title). Whitespace-trimmed before use; an empty or
    ///     whitespace-only string is treated as nil.
    /// - Returns: The import result with book identity and metadata.
    /// - Throws: `ImportError` for all failure modes.
    func importFile(
        at fileURL: URL,
        source: ImportSource,
        titleOverride: String?
    ) async throws -> ImportResult
}

extension BookImporting {
    /// Convenience overload for imports without a title override.
    func importFile(at fileURL: URL, source: ImportSource) async throws -> ImportResult {
        try await importFile(at: fileURL, source: source, titleOverride: nil)
    }
}
