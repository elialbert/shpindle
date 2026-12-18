// Purpose: Task 0233 — the highlight action card is taller at accessibility text sizes
// and never taller than the screen allows.
//
// @coordinates-with: UIKitHighlightPopoverPresenter.swift

#if canImport(UIKit)
import UIKit
import Testing
@testable import Shpindle

@MainActor
struct HighlightCardSizeTests {
    private func traits(_ category: UIContentSizeCategory) -> UITraitCollection {
        UITraitCollection(preferredContentSizeCategory: category)
    }

    @Test func defaultSizeKeepsTheOriginalHeight() {
        let size = UIKitHighlightPopoverPresenter.cardContentSize(for: traits(.large), availableHeight: 800)
        #expect(size == CGSize(width: 320, height: 380))
    }

    @Test func accessibilitySizeIsTaller() {
        let size = UIKitHighlightPopoverPresenter.cardContentSize(
            for: traits(.accessibilityExtraExtraExtraLarge), availableHeight: 900)
        #expect(size.height > 380)
        #expect(size.width == 320)
    }

    @Test func heightIsCappedToTheScreen() {
        let size = UIKitHighlightPopoverPresenter.cardContentSize(
            for: traits(.accessibilityExtraExtraExtraLarge), availableHeight: 600)
        #expect(size.height <= 600 - 96 + 0.5)
        #expect(size.height >= 380)
    }
}
#endif
