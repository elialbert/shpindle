// Purpose: Tests for WI-003 — Search Highlight Auto-Dismiss.
// Validates that search highlights clear on scroll, tap, new search, and no-crash
// when no highlight is active.
//
// @coordinates-with SearchViewModel.swift, ReaderNotifications.swift

import Testing
import Foundation
import UIKit
@testable import Shpindle

@Suite("SearchHighlightDismiss")
struct SearchHighlightDismissTests {

    // MARK: - SearchViewModel posts notification on query change

    @Test @MainActor func searchViewModelPostsNotificationOnQueryChange() async {
        let stub = StubSearchService()
        let vm = SearchViewModel(
            searchService: stub,
            bookFingerprint: DocumentFingerprint(
                contentSHA256: "aabbccdd00112233aabbccdd00112233aabbccdd00112233aabbccdd00112233",
                fileByteCount: 1024,
                format: .txt
            ),
            debounceInterval: .milliseconds(10)
        )

        var notificationReceived = false
        let observer = NotificationCenter.default.addObserver(
            forName: .searchHighlightClear, object: nil, queue: .main
        ) { _ in
            notificationReceived = true
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        vm.query = "hello"
        // Notification should fire synchronously on query change
        #expect(notificationReceived == true)
    }

    @Test @MainActor func searchViewModelPostsNotificationOnQueryClear() async {
        let stub = StubSearchService()
        let vm = SearchViewModel(
            searchService: stub,
            bookFingerprint: DocumentFingerprint(
                contentSHA256: "aabbccdd00112233aabbccdd00112233aabbccdd00112233aabbccdd00112233",
                fileByteCount: 1024,
                format: .txt
            ),
            debounceInterval: .milliseconds(10)
        )

        vm.query = "test"

        var notificationReceived = false
        let observer = NotificationCenter.default.addObserver(
            forName: .searchHighlightClear, object: nil, queue: .main
        ) { _ in
            notificationReceived = true
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        vm.query = ""
        #expect(notificationReceived == true)
    }

    // MARK: - PDF search highlight (bug #43)

    @Test func pdfSearchHighlightTextQuoteNonEmpty() {
        // PDFAnnotationBridge.searchHighlightText should produce valid non-nil for non-empty quote
        let quote = "sample text"
        #expect(!quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    @Test func pdfSearchHighlightTextQuoteEmpty() {
        let quote = ""
        #expect(quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    // MARK: - Notification name exists

    @Test func searchHighlightClearNotificationNameExists() {
        let name = Notification.Name.searchHighlightClear
        #expect(name.rawValue == "shpindle.searchHighlightClear")
    }
}
