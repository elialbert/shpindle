// Purpose: Declares what each BookFormat can do at runtime.
// A context-aware factory accounts for EPUB complexity.
//
// @coordinates-with: BookFormat.swift — convenience `capabilities` property

/// Feature flags describing what a format's reader engine supports.
struct FormatCapabilities: OptionSet, Sendable, Hashable {
    let rawValue: UInt16

    static let textSelection    = FormatCapabilities(rawValue: 1 << 0)
    static let highlights       = FormatCapabilities(rawValue: 1 << 1)
    static let bookmarks        = FormatCapabilities(rawValue: 1 << 2)
    static let search           = FormatCapabilities(rawValue: 1 << 3)
    static let tts              = FormatCapabilities(rawValue: 1 << 4)
    static let nativePagination = FormatCapabilities(rawValue: 1 << 5)
    static let unifiedReflow    = FormatCapabilities(rawValue: 1 << 6)
    static let toc              = FormatCapabilities(rawValue: 1 << 7)
    static let annotations      = FormatCapabilities(rawValue: 1 << 8)
    // MARK: - Presets

    /// Capabilities shared by every format.
    private static let universal: FormatCapabilities = [.search, .bookmarks]

    // MARK: - Context-Aware Factory

    /// Returns the capability set for `format`, optionally considering
    /// whether an EPUB has complex layout (fixed-layout, heavy CSS, SVG pages).
    ///
    /// - Parameters:
    ///   - format: The book format.
    ///   - isComplexEPUB: When `true` the EPUB loses `.unifiedReflow`.
    ///     Ignored for non-EPUB formats.
    /// - Returns: The resolved capability set.
    static func capabilities(
        for format: BookFormat,
        isComplexEPUB: Bool = false
    ) -> FormatCapabilities {
        switch format {
        case .txt, .md:
            // Retired formats (task 0032): no reader, so no capabilities.
            return []

        case .epub:
            var caps: FormatCapabilities = [
                .textSelection, .highlights, .tts,
                .nativePagination, .toc, .annotations,
            ]
            caps.formUnion(universal)
            if !isComplexEPUB {
                caps.insert(.unifiedReflow)
            }
            return caps

        case .pdf:
            var caps: FormatCapabilities = [
                .textSelection, .highlights,
                .nativePagination, .annotations,
            ]
            caps.formUnion(universal)
            // PDF never gets TTS or unifiedReflow.
            return caps

        case .azw3:
            // No on-device Kindle reader (task 0033): nothing to offer.
            return []
        }
    }
}
