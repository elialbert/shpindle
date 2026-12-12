import Foundation

/// Formatting utilities for VoiceOver-accessible labels.
enum AccessibilityFormatters {

    // MARK: - Format Badge

    /// Returns an accessible format description (e.g., "EPUB format").
    static func accessibleFormatBadge(format: String) -> String {
        let badge = ReadingTimeFormatter.formatBadgeLabel(format: format)
        if badge.isEmpty {
            return "Unknown format"
        }
        return "\(badge) format"
    }

    // MARK: - Book Description

    /// Constructs a complete VoiceOver description for a book item.
    static func accessibleBookDescription(
        title: String,
        author: String?,
        format: String,
        isFileMissing: Bool = false
    ) -> String {
        var parts: [String] = [title]

        if let author, !author.isEmpty {
            parts.append("by \(author)")
        }

        parts.append(accessibleFormatBadge(format: format))

        // The visual "Missing" chip is hidden from VoiceOver with the rest of
        // the cell's children, so the state has to live in the label (0113).
        if isFileMissing { parts.append("file missing") }

        return parts.joined(separator: ", ")
    }

    // MARK: - Page Indicator

    /// Returns an accessible page indicator (e.g., "Page 5 of 20").
    static func accessiblePageIndicator(current: Int, total: Int) -> String {
        "Page \(current) of \(total)"
    }
}
