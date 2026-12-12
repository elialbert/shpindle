// Purpose: Unit tests for the in-navigator ink layer's page state (task 0026):
// a probed page wins over the locator, invalidation forgets it, and a turn
// whose page could not be probed shows no page rather than the old one.

import Foundation
import Testing
@testable import Shpindle

@Suite("Ink page layer model (task 0026)")
@MainActor
struct InkPageLayerModelTests {

    private func page(_ href: String, scrollX: Double) -> InkDisplayedPage {
        InkDisplayedPage(
            href: href,
            metrics: InkRenderedPageMetrics(pageCount: 4, scrollOffsetX: scrollX, viewportWidth: 393, scrollWidth: 1572)
        )
    }

    @Test("Starts from the locator, then follows each probed page")
    func followsProbedPage() {
        let model = InkPageLayerModel()
        model.updateLocator(href: "/OEBPS/c1.xhtml", progression: 0.25, position: 2)
        #expect(model.pageQuery == InkPageQuery(href: "OEBPS/c1.xhtml", progression: 0.25, position: 2))

        model.showDisplayedPage(page("OEBPS/c1.xhtml", scrollX: 786))
        #expect(model.pageQuery == InkPageQuery(href: "OEBPS/c1.xhtml", progression: nil, position: nil))
        #expect(model.renderedMetricsByHref["OEBPS/c1.xhtml"]?.scrollOffsetX == 786)

        // A late locator for the page a cancelled swipe left does not move the ink.
        model.updateLocator(href: "/OEBPS/c2.xhtml", progression: 0, position: 9)
        #expect(model.pageQuery?.href == "OEBPS/c1.xhtml")
    }

    @Test("An unidentified turned page shows nothing until the next probe")
    func awaitingUntilProbed() {
        let model = InkPageLayerModel()
        model.showDisplayedPage(page("OEBPS/c1.xhtml", scrollX: 0))
        model.markDisplayedPageUnknown()
        #expect(model.pageQuery == nil)
        model.showDisplayedPage(page("OEBPS/c2.xhtml", scrollX: 0))
        #expect(model.pageQuery?.href == "OEBPS/c2.xhtml")
    }

    @Test("Invalidating pagination forgets the probed page and every measurement")
    func invalidationClears() {
        let model = InkPageLayerModel()
        model.updateLocator(href: "OEBPS/c1.xhtml", progression: 0.5, position: 3)
        model.showDisplayedPage(page("OEBPS/c1.xhtml", scrollX: 393))
        model.invalidateRenderedPagination()
        #expect(model.renderedMetricsByHref.isEmpty)
        #expect(model.pageQuery == InkPageQuery(href: "OEBPS/c1.xhtml", progression: 0.5, position: 3))
    }

    @Test("Without a session there is no ink to show")
    func noSessionNoInk() {
        let model = InkPageLayerModel()
        model.showDisplayedPage(page("OEBPS/c1.xhtml", scrollX: 0))
        let visible = model.visibleInk()
        #expect(visible.own.isEmpty && visible.teammate.isEmpty && visible.unanchoredOwn.isEmpty)
    }
}
