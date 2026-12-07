// Purpose: Unused SwiftData entity left over from the removed web-novel sources.
// It stays registered so existing stores keep opening; task 0034 drops it with
// the rest of the schema cleanup.

import Foundation
import SwiftData

@Model
final class BookSource {
    // MARK: - Identity

    /// Unique source identifier — the base URL of the content source.
    @Attribute(.unique) var sourceURL: String

    /// Human-readable display name for the source.
    var sourceName: String

    /// Optional grouping label for organizing sources.
    var sourceGroup: String?

    /// Source content type: 0=text, 1=audio, 2=image, 3=file.
    var sourceType: Int

    /// Whether this source is active for searches.
    var enabled: Bool

    // MARK: - Configuration

    /// URL template for search. Uses `{{key}}` as keyword placeholder.
    var searchURL: String?

    /// JSON string for custom HTTP headers (User-Agent, Cookie, etc.).
    var header: String?

    // MARK: - Rule Data (JSON blobs)

    /// Raw JSON bytes for search extraction rules.
    var ruleSearchData: Data?

    /// Raw JSON bytes for book info extraction rules.
    var ruleBookInfoData: Data?

    /// Raw JSON bytes for TOC extraction rules.
    var ruleTocData: Data?

    /// Raw JSON bytes for content extraction rules.
    var ruleContentData: Data?

    // MARK: - Compatibility

    /// Compatibility level with VReader's rule engine: "Full", "Limited", "Unsupported".
    /// - Full: CSS selectors + regex only (all rules supported).
    /// - Limited: Contains XPath-only rules (deferred; source imported but flagged).
    /// - Unsupported: Requires JS execution (imported but marked non-functional).
    var compatibilityLevel: String?

    // MARK: - Metadata

    /// When this source was last updated (import or edit).
    var lastUpdateTime: Date?

    /// User-defined ordering position.
    var customOrder: Int

    // MARK: - Init

    init(
        sourceURL: String,
        sourceName: String,
        sourceGroup: String? = nil,
        sourceType: Int = 0,
        enabled: Bool = true,
        searchURL: String? = nil,
        header: String? = nil,
        customOrder: Int = 0
    ) {
        self.sourceURL = sourceURL
        self.sourceName = sourceName
        self.sourceGroup = sourceGroup
        self.sourceType = sourceType
        self.enabled = enabled
        self.searchURL = searchURL
        self.header = header
        self.customOrder = customOrder
    }
}
