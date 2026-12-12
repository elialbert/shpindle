// Purpose: Tests for AccessibilityFormatters — VoiceOver-friendly text formatting.

import Testing
import Foundation
@testable import Shpindle

@Suite("AccessibilityFormatters")
struct AccessibilityFormattersTests {

    // MARK: - accessibleFormatBadge

    @Test func formatBadgeEpub() {
        #expect(AccessibilityFormatters.accessibleFormatBadge(format: "epub") == "EPUB format")
    }

    @Test func formatBadgePdf() {
        #expect(AccessibilityFormatters.accessibleFormatBadge(format: "pdf") == "PDF format")
    }

    @Test func formatBadgeTxt() {
        #expect(AccessibilityFormatters.accessibleFormatBadge(format: "txt") == "TXT format")
    }

    @Test func formatBadgeEmpty() {
        #expect(AccessibilityFormatters.accessibleFormatBadge(format: "") == "Unknown format")
    }

    @Test func formatBadgeMixedCase() {
        #expect(AccessibilityFormatters.accessibleFormatBadge(format: "Epub") == "EPUB format")
    }

    // MARK: - accessibleBookDescription

    @Test func bookDescriptionFullInfo() {
        let result = AccessibilityFormatters.accessibleBookDescription(
            title: "The Great Gatsby",
            author: "F. Scott Fitzgerald",
            format: "epub"
        )
        #expect(result == "The Great Gatsby, by F. Scott Fitzgerald, EPUB format")
    }

    @Test func bookDescriptionNoAuthor() {
        let result = AccessibilityFormatters.accessibleBookDescription(
            title: "README",
            author: nil,
            format: "txt"
        )
        #expect(result == "README, TXT format")
    }

    @Test func bookDescriptionWithAuthor() {
        let result = AccessibilityFormatters.accessibleBookDescription(
            title: "New Book",
            author: "Author",
            format: "pdf"
        )
        #expect(result == "New Book, by Author, PDF format")
    }

    @Test func bookDescriptionMinimal() {
        let result = AccessibilityFormatters.accessibleBookDescription(
            title: "Untitled",
            author: nil,
            format: "epub"
        )
        #expect(result == "Untitled, EPUB format")
    }

    @Test func bookDescriptionUnicodeTitle() {
        let result = AccessibilityFormatters.accessibleBookDescription(
            title: "三体",
            author: "刘慈欣",
            format: "epub"
        )
        #expect(result == "三体, by 刘慈欣, EPUB format")
    }

    @Test func bookDescriptionVeryLongTitle() {
        let longTitle = String(repeating: "A", count: 500)
        let result = AccessibilityFormatters.accessibleBookDescription(
            title: longTitle,
            author: nil,
            format: "pdf"
        )
        #expect(result.hasPrefix("AAAAA"))
        #expect(result.hasSuffix("PDF format"))
    }

    // MARK: - accessiblePageIndicator

    @Test func pageIndicatorNormal() {
        #expect(AccessibilityFormatters.accessiblePageIndicator(current: 5, total: 20) == "Page 5 of 20")
    }

    @Test func pageIndicatorFirstPage() {
        #expect(AccessibilityFormatters.accessiblePageIndicator(current: 1, total: 100) == "Page 1 of 100")
    }

    @Test func pageIndicatorLastPage() {
        #expect(AccessibilityFormatters.accessiblePageIndicator(current: 100, total: 100) == "Page 100 of 100")
    }

    @Test func pageIndicatorZeroTotal() {
        #expect(AccessibilityFormatters.accessiblePageIndicator(current: 0, total: 0) == "Page 0 of 0")
    }
}
