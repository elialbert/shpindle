// Purpose: Pure value-type parser that turns the `?position=<value>` URL
// parameter from `shpindle-debug://open` into a typed `DebugPosition` per
// book format. Native-mode-only — unified-renderer mode is rejected at the
// call site (RealDebugBridgeContext.open).
//
// DEBUG-only. No OS dependencies, no actor isolation; safe to call from
// any context.
//
// @coordinates-with: DebugCommand.swift (URL grammar),
//   RealDebugBridgeContext.swift (consumer),
//   dev-docs/plans/20260503-feature-48-debugbridge-probe-completion.md (#49 WI-7)

#if DEBUG

import Foundation

/// Typed position payload after parsing the per-format `position` string.
/// The bridge converts this to a `Locator` (`locator(bookFingerprint:)`) and
/// drives the active reader via the production `.readerNavigateToLocator`
/// path (Bug #257) — no parallel seek implementation.
enum DebugPosition: Equatable, Sendable {
    /// EPUB: opaque CFI string (validated only for non-emptiness here;
    /// real CFI parsing happens inside the EPUB bridge).
    case epubCFI(String)
    /// PDF: 1-based page number.
    case pdfPage(Int)

    /// Bug #257: convert this typed position into a `Locator` so the bridge
    /// can drive the reader through the same `.readerNavigateToLocator`
    /// notification that TOC / search / restore use — there is no separate
    /// DEBUG-only seek path. Returns nil only when `Locator.validated`
    /// rejects the fields, so callers fail loudly rather than navigating
    /// to a malformed locator.
    ///
    /// Per-format mapping:
    /// - `.pdfPage(n)` → `Locator.page = n - 1` (the URL value is 1-based;
    ///   `Locator.page` is the 0-based PDFKit page index the PDF reader's
    ///   navigate handler feeds straight into `pageDidChange`).
    /// - `.epubCFI(s)` → `Locator.cfi = s`.
    func locator(bookFingerprint: DocumentFingerprint) -> Locator? {
        switch self {
        case .pdfPage(let page):
            // URL value is 1-based; Locator.page is the 0-based PDFKit index.
            return Locator.validated(
                bookFingerprint: bookFingerprint,
                page: max(0, page - 1)
            )
        case .epubCFI(let cfi):
            return Locator.validated(
                bookFingerprint: bookFingerprint,
                cfi: cfi
            )
        }
    }
}

/// Errors thrown by `DebugPositionResolver.resolve(_:format:)`.
enum DebugPositionResolverError: Error, Equatable {
    /// Format string didn't match any supported `BookFormat` raw value.
    case unknownFormat(String)
    /// Position string didn't match the format's expected shape.
    case invalidPositionForFormat(format: String, position: String, reason: String)
    /// Format is recognized but has no reader (retired TXT / Markdown).
    case formatUnsupported(format: String)
}

/// Pure parser. Stateless; tests construct it directly.
enum DebugPositionResolver {

    /// Resolve a `position` string against a book format.
    /// - Parameters:
    ///   - position: Raw URL-decoded string from the `?position=` param.
    ///   - format: BookFormat raw value ("epub", "azw3", "pdf").
    /// - Returns: Typed `DebugPosition`.
    /// - Throws: `DebugPositionResolverError` on shape mismatch.
    static func resolve(_ position: String, format: String) throws -> DebugPosition {
        guard let bookFormat = BookFormat(rawValue: format.lowercased()) else {
            throw DebugPositionResolverError.unknownFormat(format)
        }
        switch bookFormat {
        case .txt, .md:
            // Retired formats have no reader to position.
            throw DebugPositionResolverError.formatUnsupported(format: format)
        case .epub:
            // EPUB CFI strings start with "epubcfi(" or are the simpler
            // "href#fragment" form. We don't validate the full CFI grammar
            // here — the EPUB bridge does that — just reject empty input.
            guard !position.isEmpty else {
                throw DebugPositionResolverError.invalidPositionForFormat(
                    format: format,
                    position: position,
                    reason: "EPUB position must not be empty."
                )
            }
            return .epubCFI(position)
        case .azw3:
            // No Kindle reader (task 0033).
            throw DebugPositionResolverError.formatUnsupported(format: format)
        case .pdf:
            // PDF page numbers are 1-based.
            guard let page = Int(position), page >= 1 else {
                throw DebugPositionResolverError.invalidPositionForFormat(
                    format: format,
                    position: position,
                    reason: "Expected 1-based page number (e.g. \"3\")."
                )
            }
            return .pdfPage(page)
        }
    }
}

#endif
