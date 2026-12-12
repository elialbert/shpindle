// Purpose: State behind the ink layer that lives inside Readium's navigator
// view (task 0026). Page turns slide every navigator subview, so ink drawn
// there moves with the page; this model decides which page's ink it shows.
//
// Key decisions:
// - The page probed from the live WebView right after a turn wins over
//   Readium's locator, which lands later and can name a page a cancelled
//   swipe already turned back from.
// - A turned page that could not be probed shows no ink rather than the
//   previous page's ink, until the next measurement identifies it.
// - Where probes return nothing at all (Readium's fixed-layout spreads), the
//   locator decides, as it did before the layer moved into the navigator.
//
// @coordinates-with: InkDisplayedPage.swift, InkPageLayerView.swift,
//   ReadiumReaderCoordinator+InkLayer.swift, ReadiumEPUBHost+Ink.swift

import Foundation
import Observation

@MainActor
@Observable
final class InkPageLayerModel {
    var session: InkDrawingSession?
    var readingOrderHrefs: [String] = []
    var publicationPositionsByHref: [String: [InkPublicationPosition]] = [:]
    private(set) var renderedMetricsByHref: [String: InkRenderedPageMetrics] = [:]

    /// Rendering inputs, mirrored from the host so the layer draws the same
    /// content box and blend as the host's draw-mode overlay.
    var contentBox: CGRect = .zero
    var isDarkTheme = false
    /// Task 0157: `LowLight.factor` for stroke colours; 1 outside the Dark theme.
    var lowLightFactor = 1.0

    private var locatorHref: String?
    private var locatorProgression: Double?
    private var locatorPosition: Int?
    private var displayedHref: String?
    private var awaitingDisplayedPage = false

    /// The page ink resolution looks up, nil when none is known.
    var pageQuery: InkPageQuery? {
        InkPageQuery.current(
            displayedHref: displayedHref,
            awaitingDisplayedPage: awaitingDisplayedPage,
            locatorHref: locatorHref,
            locatorProgression: locatorProgression,
            locatorPosition: locatorPosition
        )
    }

    func updateLocator(href: String, progression: Double?, position: Int?) {
        locatorHref = href
        locatorProgression = progression
        locatorPosition = position
    }

    /// Records the measured pagination of a spine resource that may not be on screen.
    func recordRenderedMetrics(_ metrics: InkRenderedPageMetrics, forHref href: String) {
        renderedMetricsByHref[href] = metrics
    }

    /// The page on screen now, probed from the live WebView.
    func showDisplayedPage(_ page: InkDisplayedPage) {
        renderedMetricsByHref[page.href] = page.metrics
        displayedHref = page.href
        awaitingDisplayedPage = false
    }

    /// A turn landed on a page the probe could not identify.
    func markDisplayedPageUnknown() {
        displayedHref = nil
        awaitingDisplayedPage = true
    }

    /// Shows the page a turn's probes found, or what to do without one.
    func applyTurnProbe(_ probe: InkTurnProbe) {
        switch probe {
        case .turned(let page): showDisplayedPage(page)
        case .samePage: markDisplayedPageUnknown()
        case .unavailable: followLocator()
        }
    }

    /// A measurement could not probe the page. An unidentified page falls back
    /// to the locator, which that measurement's location change just updated;
    /// a page already probed stays.
    func measurementProbeFailed() {
        if awaitingDisplayedPage { followLocator() }
    }

    private func followLocator() {
        displayedHref = nil
        awaitingDisplayedPage = false
    }

    /// Layout changed: every measurement is stale. Falls back to the locator
    /// until the next probe.
    func invalidateRenderedPagination() {
        renderedMetricsByHref = [:]
        displayedHref = nil
        awaitingDisplayedPage = false
    }

    /// Own and teammate ink on the page on screen.
    func visibleInk() -> (
        own: [InkAnnotationRecord],
        teammate: [TeammateInkAnnotationRecord],
        unanchoredOwn: [InkAnnotationRecord]
    ) {
        guard let session, let query = pageQuery else { return ([], [], []) }
        let resolved = InkRenderedPagePagination.resolveCurrentPageAndSlices(
            currentHref: query.href,
            locatorProgression: query.progression,
            locatorPosition: query.position,
            renderedMetricsByHref: renderedMetricsByHref,
            publicationPositionsByHref: publicationPositionsByHref
        )
        return session.visibleInk(
            currentHref: query.href,
            currentPageIndex: resolved.currentPageIndex,
            availableHrefs: readingOrderHrefs,
            pagesByHref: resolved.pagesByHref
        )
    }
}
