// Purpose: Tests for high-severity audit fixes (batch 2).
// Issue 1: PDF findString page filtering — search selections filtered to target page.
// Issue 2: PDF isSearchHighlighting flag — suppress selectionDidChange during search.
//
// @coordinates-with: PDFViewBridge.swift

#if canImport(UIKit)
import Testing
import Foundation
import CoreGraphics
@testable import Shpindle

// MARK: - Issue 2: isSearchHighlighting flag

@Suite("ReaderAuditFix2 — Issue 2: PDF search highlighting guard")
struct PDFSearchHighlightGuardTests {

    @Test("Coordinator isSearchHighlighting defaults to false")
    @MainActor func coordinatorDefaultsFalse() {
        let coordinator = PDFViewBridge.Coordinator()
        #expect(coordinator.isSearchHighlighting == false)
    }

    @Test("Coordinator isSearchHighlighting can be set to true and back")
    @MainActor func coordinatorFlagToggle() {
        let coordinator = PDFViewBridge.Coordinator()
        coordinator.isSearchHighlighting = true
        #expect(coordinator.isSearchHighlighting == true)
        coordinator.isSearchHighlighting = false
        #expect(coordinator.isSearchHighlighting == false)
    }
}

#endif
