// Purpose: Tests that verify VoiceOver accessibility text is properly formatted.
// Covers reading time labels, page indicators, file availability, and book descriptions.

import Testing
import Foundation
@testable import Shpindle

@Suite("VoiceOverAudit")
struct VoiceOverAuditTests {

    // MARK: - Page indicator is complete sentences

    @Test func pageIndicatorContainsPageWord() {
        let result = AccessibilityFormatters.accessiblePageIndicator(current: 3, total: 10)
        #expect(result.contains("Page"))
        #expect(result.contains("of"))
    }

    @Test func pageIndicatorContainsBothNumbers() {
        let result = AccessibilityFormatters.accessiblePageIndicator(current: 42, total: 315)
        #expect(result.contains("42"))
        #expect(result.contains("315"))
    }

    // MARK: - Format badge is expanded

    @Test func formatBadgeAlwaysIncludesFormatWord() {
        let formats = ["epub", "pdf", "txt", "md", "unknown"]
        for format in formats {
            let result = AccessibilityFormatters.accessibleFormatBadge(format: format)
            #expect(result.contains("format"))
        }
    }

    // MARK: - Book description is well-formed

    @Test func bookDescriptionPartsAreSeparatedByCommas() {
        let result = AccessibilityFormatters.accessibleBookDescription(
            title: "Test Book",
            author: "Author",
            format: "epub"
        )
        let parts = result.components(separatedBy: ", ")
        #expect(parts.count >= 3)
    }

    @Test func bookDescriptionWithEmptyAuthorOmitsBy() {
        let result = AccessibilityFormatters.accessibleBookDescription(
            title: "Solo",
            author: nil,
            format: "pdf"
        )
        #expect(!result.contains("by"))
    }

    // MARK: - Error messages are user-safe

    @Test func errorMessagesNeverContainFilePaths() {
        let errors: [Error] = [
            ImportError.fileNotReadable("/Users/john/Documents/private.epub"),
            ImportError.sandboxCopyFailed("/var/containers/Bundle/Application/abc123/"),
            ImportError.hashComputationFailed("/tmp/hash_error"),
        ]
        for error in errors {
            let msg = ErrorMessageAuditor.sanitize(error)
            #expect(!msg.contains("/Users"))
            #expect(!msg.contains("/var"))
            #expect(!msg.contains("/tmp"))
        }
    }

    @Test func errorMessagesNeverContainStackTraces() {
        let errors: [Error] = [
            SearchIndexError.queryFailed("at line 42 in /src/handler.swift"),
            SearchIndexError.indexFailed("Thread 1: signal SIGABRT"),
        ]
        for error in errors {
            let msg = ErrorMessageAuditor.sanitize(error)
            #expect(!msg.contains("line 42"))
            #expect(!msg.contains("SIGABRT"))
        }
    }
}
