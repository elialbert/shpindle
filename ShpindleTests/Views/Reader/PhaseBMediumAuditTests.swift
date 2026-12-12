// Purpose: Tests for Phase B medium-severity audit fixes (Issues 5-10).
// Issue 6: EPUB chapter navigation resets currentPaginationPage.
// Issue 10: EPUB unified loading reports skipped chapters.
//
// @coordinates-with: PageTurnAnimator.swift, ReaderContainerView.swift

#if canImport(UIKit)
import Testing
import Foundation
import CoreGraphics
import UIKit
@testable import Shpindle

// MARK: - Issue 6: EPUB chapter navigation resets pagination page

@Suite("PhaseBMediumAudit — Issue 6: chapter navigation resets pagination page")
struct EPUBChapterNavPaginationResetTests {

    @Test("BasePageNavigator reset sets currentPage to 0")
    @MainActor
    func pageNavigatorResetSetsPageToZero() {
        let nav = BasePageNavigator()
        nav.totalPages = 10
        nav.nextPage()
        nav.nextPage()
        nav.nextPage()
        #expect(nav.currentPage == 3)

        nav.reset()
        #expect(nav.currentPage == 0)
    }

    @Test("BasePageNavigator reset clears totalPages")
    @MainActor
    func pageNavigatorResetClearsTotalPages() {
        let nav = BasePageNavigator()
        nav.totalPages = 10
        nav.nextPage()

        nav.reset()
        #expect(nav.totalPages == 0)
    }

    @Test("BasePageNavigator reset from various states")
    @MainActor
    func pageNavigatorResetFromVariousStates() {
        let nav = BasePageNavigator()

        // Reset from empty state (no-op essentially)
        nav.reset()
        #expect(nav.currentPage == 0)
        #expect(nav.totalPages == 0)

        // Reset from middle of book
        nav.totalPages = 50
        nav.jumpToPage(25)
        nav.reset()
        #expect(nav.currentPage == 0)
        #expect(nav.totalPages == 0)
    }
}

// MARK: - Issue 10: EPUB unified loading skipped chapter reporting

@Suite("PhaseBMediumAudit — Issue 10: EPUB unified load skipped chapter count")
@MainActor
struct EPUBUnifiedLoadSkippedChaptersTests {

    @Test("EPUBTextStripper.attributedString returns nil for invalid HTML")
    func stripperReturnsNilForInvalidHTML() {
        // attributedString(from:) should return nil for content it can't process
        let result = EPUBTextStripper.attributedString(from: "")
        #expect(result == nil, "Empty HTML should return nil")
    }

    @Test("EPUBTextStripper.attributedString returns content for valid HTML")
    func stripperReturnsContentForValidHTML() {
        let html = "<html><body><p>Hello World</p></body></html>"
        let result = EPUBTextStripper.attributedString(from: html)
        #expect(result != nil, "Valid HTML should return attributed string")
    }

    @Test("EPUBTextStripper.shouldUseNative detects complex HTML")
    func stripperDetectsComplexHTML() {
        // Complex HTML (with SVG, MathML, etc.) should be flagged
        let complexHTML = "<html><body><svg><circle/></svg></body></html>"
        let isComplex = EPUBTextStripper.shouldUseNative(html: complexHTML)
        #expect(isComplex, "HTML with SVG should be detected as complex")
    }

    @Test("Unified EPUB load should count skipped chapters")
    func unifiedLoadCountsSkippedChapters() {
        // UnifiedEPUBLoadResult should track skipped chapter count
        let result = UnifiedEPUBLoadResult(
            text: "Combined text",
            attributedText: NSAttributedString(string: "Combined text"),
            skippedChapterCount: 3,
            totalChapterCount: 10
        )
        #expect(result.skippedChapterCount == 3)
        #expect(result.totalChapterCount == 10)
        #expect(result.hasSkippedChapters)
    }

    @Test("UnifiedEPUBLoadResult with no skipped chapters reports clean")
    func noSkippedChaptersIsClean() {
        let result = UnifiedEPUBLoadResult(
            text: "All chapters loaded",
            attributedText: NSAttributedString(string: "All chapters loaded"),
            skippedChapterCount: 0,
            totalChapterCount: 5
        )
        #expect(result.skippedChapterCount == 0)
        #expect(!result.hasSkippedChapters)
    }

    @Test("UnifiedEPUBLoadResult with all chapters failed")
    func allChaptersFailed() {
        let result = UnifiedEPUBLoadResult(
            text: nil,
            attributedText: nil,
            skippedChapterCount: 5,
            totalChapterCount: 5
        )
        #expect(result.allChaptersFailed)
        #expect(result.hasSkippedChapters)
    }

    @Test("UnifiedEPUBLoadResult edge case: zero total chapters")
    func zeroTotalChapters() {
        let result = UnifiedEPUBLoadResult(
            text: nil,
            attributedText: nil,
            skippedChapterCount: 0,
            totalChapterCount: 0
        )
        #expect(!result.hasSkippedChapters)
        #expect(result.allChaptersFailed) // empty book = all failed
    }
}
#endif
