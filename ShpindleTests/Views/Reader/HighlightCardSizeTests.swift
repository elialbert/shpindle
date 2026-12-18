// Purpose: Task 0233 — the highlight action card is capped to the screen height and
// scrolls beyond that.
//
// @coordinates-with: UIKitHighlightPopoverPresenter.swift

#if canImport(UIKit)
import UIKit
import Testing
@testable import Shpindle

@MainActor
struct HighlightCardSizeTests {
    @Test func capLeavesAMarginOnTallScreens() {
        #expect(UIKitHighlightPopoverPresenter.maxCardHeight(availableHeight: 900) == 804)
    }

    @Test func capNeverDropsBelowTheOriginalHeight() {
        #expect(UIKitHighlightPopoverPresenter.maxCardHeight(availableHeight: 300) == 380)
    }

    @Test func unknownHeightFallsBackToAGenerousCap() {
        #expect(UIKitHighlightPopoverPresenter.maxCardHeight(availableHeight: 0) == 640)
    }
}
#endif
