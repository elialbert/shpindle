// Purpose: Regression tests for PR #31 review P2-2 (task 0026). Readium's
// fixed-layout two-page wrapper returns nothing for script evaluation without an
// href, so every ink probe fails there. A turn whose probes all failed must
// fall back to Readium's locator, not hide ink until pagination is invalidated.

import Foundation
import Testing
@testable import Shpindle

@Suite("Ink page probe after a turn (task 0026, PR #31 review P2-2)")
@MainActor
struct InkTurnProbeTests {

    private func page(_ href: String, scrollX: Double) -> InkDisplayedPage {
        InkDisplayedPage(
            href: href,
            metrics: InkRenderedPageMetrics(pageCount: 4, scrollOffsetX: scrollX, viewportWidth: 393, scrollWidth: 1572)
        )
    }

    @Test("A probe naming a page other than the pre-turn page identifies the turn")
    func turnedPage() {
        let before = page("OEBPS/c1.xhtml", scrollX: 0)
        let after = page("OEBPS/c1.xhtml", scrollX: 393)
        let previous = InkTurnProbe.key(before)
        #expect(InkTurnProbe.evaluate([nil, before, after], previousKey: previous) == .turned(after))
    }

    @Test("Probes that only ever report the pre-turn page leave the page unidentified")
    func samePageOnly() {
        let before = page("OEBPS/c1.xhtml", scrollX: 0)
        let previous = InkTurnProbe.key(before)
        #expect(InkTurnProbe.evaluate([before, nil, before], previousKey: previous) == .samePage)
    }

    @Test("Probes that all fail mean probing is unavailable here")
    func allFailed() {
        let before = page("OEBPS/c1.xhtml", scrollX: 0)
        #expect(InkTurnProbe.evaluate([nil, nil, nil], previousKey: InkTurnProbe.key(before)) == .unavailable)
        #expect(InkTurnProbe.evaluate([], previousKey: nil) == .unavailable)
    }

    @Test("A fixed-layout spread whose probes all fail keeps showing ink from the locator")
    func unavailableProbeFollowsLocator() {
        let model = InkPageLayerModel()
        model.updateLocator(href: "OEBPS/p1.xhtml", progression: 0, position: 1)
        model.applyTurnProbe(.unavailable)
        #expect(model.pageQuery == InkPageQuery(href: "OEBPS/p1.xhtml", progression: 0, position: 1))

        // Each later locator moves the ink with it.
        model.updateLocator(href: "OEBPS/p3.xhtml", progression: 0, position: 3)
        #expect(model.pageQuery?.href == "OEBPS/p3.xhtml")
    }

    @Test("A turn that probed only the old page hides ink until the next probe")
    func samePageHidesInk() {
        let model = InkPageLayerModel()
        model.showDisplayedPage(page("OEBPS/c1.xhtml", scrollX: 0))
        model.applyTurnProbe(.samePage)
        #expect(model.pageQuery == nil)
        model.applyTurnProbe(.turned(page("OEBPS/c2.xhtml", scrollX: 0)))
        #expect(model.pageQuery?.href == "OEBPS/c2.xhtml")
    }

    @Test("A failed measurement probe recovers an unidentified page from the locator")
    func failedMeasurementRecovers() {
        let model = InkPageLayerModel()
        model.updateLocator(href: "OEBPS/c1.xhtml", progression: 0.5, position: 3)
        model.showDisplayedPage(page("OEBPS/c1.xhtml", scrollX: 0))
        model.applyTurnProbe(.samePage)
        #expect(model.pageQuery == nil)

        model.updateLocator(href: "OEBPS/c2.xhtml", progression: 0, position: 4)
        model.measurementProbeFailed()
        #expect(model.pageQuery == InkPageQuery(href: "OEBPS/c2.xhtml", progression: 0, position: 4))
    }

    @Test("A failed measurement probe does not override a page that was probed")
    func failedMeasurementKeepsProbedPage() {
        let model = InkPageLayerModel()
        model.showDisplayedPage(page("OEBPS/c1.xhtml", scrollX: 393))
        model.updateLocator(href: "OEBPS/c2.xhtml", progression: 0, position: 9)
        model.measurementProbeFailed()
        #expect(model.pageQuery?.href == "OEBPS/c1.xhtml")
    }
}
