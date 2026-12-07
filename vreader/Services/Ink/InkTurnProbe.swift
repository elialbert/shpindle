// Purpose: Outcome of probing the page on screen right after a page turn
// (task 0026). WebKit can report the pre-turn scroll position for a moment, so a
// probe naming the old page is retried; a probe that returns nothing at all
// means probing is unavailable here (Readium's fixed-layout two-page wrapper
// returns no result for script evaluation without an href), and ink then
// follows Readium's locator.
//
// @coordinates-with: ReadiumReaderCoordinator+InkLayer.swift, InkPageLayerModel.swift

import Foundation

enum InkTurnProbe: Equatable, Sendable {
    /// A probe named a page other than the one shown before the turn.
    case turned(InkDisplayedPage)
    /// Probes only reported the pre-turn page: the page on screen is unknown.
    case samePage
    /// No probe returned a page.
    case unavailable

    /// Classifies the probe results of one turn so far, in order.
    static func evaluate(_ results: [InkDisplayedPage?], previousKey: String?) -> InkTurnProbe {
        var probedAny = false
        for case let page? in results {
            if key(page) != previousKey { return .turned(page) }
            probedAny = true
        }
        return probedAny ? .samePage : .unavailable
    }

    /// Identifies a page by resource and page index within it.
    static func key(_ page: InkDisplayedPage) -> String {
        let index = InkRenderedPagePagination.currentPageIndex(locatorProgression: nil, metrics: page.metrics)
        return "\(page.href)#\(index)"
    }
}
