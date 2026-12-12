// Purpose: Unit tests for the post-turn displayed-page probe (task 0026): the
// JS result decode, matching the WebView's resource path to a reading-order
// href, and choosing the probed page over Readium's late locator.

import Foundation
import Testing
@testable import Shpindle

@Suite("Ink displayed-page probe (task 0026)")
struct InkDisplayedPageTests {

    private let hrefs = ["OEBPS/chapter1.xhtml", "OEBPS/chapter2.xhtml", "OEBPS/text/chapter1.xhtml"]

    // MARK: - Href matching

    @Test("Matches the served resource path to its reading-order href by suffix")
    func matchesBySuffix() {
        #expect(InkDisplayedPage.matchHref(path: "/OEBPS/chapter2.xhtml", readingOrderHrefs: hrefs)
            == "OEBPS/chapter2.xhtml")
        #expect(InkDisplayedPage.matchHref(path: "/pub/abc123/OEBPS/chapter1.xhtml", readingOrderHrefs: hrefs)
            == "OEBPS/chapter1.xhtml")
    }

    @Test("Prefers the longest href when several are suffixes of the path")
    func prefersLongestSuffix() {
        let nested = ["chapter1.xhtml", "text/chapter1.xhtml"]
        #expect(InkDisplayedPage.matchHref(path: "/x/text/chapter1.xhtml", readingOrderHrefs: nested)
            == "text/chapter1.xhtml")
    }

    @Test("Requires a whole path component, not a partial file-name suffix")
    func requiresComponentBoundary() {
        #expect(InkDisplayedPage.matchHref(path: "/OEBPS/xchapter2.xhtml", readingOrderHrefs: hrefs) == nil)
        #expect(InkDisplayedPage.matchHref(path: "", readingOrderHrefs: hrefs) == nil)
        #expect(InkDisplayedPage.matchHref(path: "/OEBPS/chapter2.xhtml", readingOrderHrefs: []) == nil)
    }

    @Test("Compares percent-decoded forms, including CJK and spaces")
    func decodesPercentEncoding() {
        let unicode = ["Text/第一章.xhtml", "Text/chapter%202.xhtml"]
        #expect(InkDisplayedPage.matchHref(
            path: "/Text/%E7%AC%AC%E4%B8%80%E7%AB%A0.xhtml", readingOrderHrefs: unicode
        ) == "Text/第一章.xhtml")
        #expect(InkDisplayedPage.matchHref(path: "/Text/chapter 2.xhtml", readingOrderHrefs: unicode)
            == "Text/chapter%202.xhtml")
    }

    @Test("Ignores a fragment or leading slash in reading-order hrefs")
    func normalizesReadingOrderHrefs() {
        #expect(InkDisplayedPage.matchHref(path: "/OEBPS/c.xhtml", readingOrderHrefs: ["/OEBPS/c.xhtml#top"])
            == "OEBPS/c.xhtml")
    }

    // MARK: - Decode

    @Test("Decodes metrics and href from the probe result")
    func decodesProbeResult() throws {
        let page = try #require(InkDisplayedPage.decode(
            from: [4, 786, 393, 1572, "/OEBPS/chapter2.xhtml"], readingOrderHrefs: hrefs
        ))
        #expect(page.href == "OEBPS/chapter2.xhtml")
        #expect(page.metrics == InkRenderedPageMetrics(
            pageCount: 4, scrollOffsetX: 786, viewportWidth: 393, scrollWidth: 1572
        ))
    }

    @Test("Rejects missing, short, non-string-path, unready and unmatched results")
    func rejectsInvalidResults() {
        #expect(InkDisplayedPage.decode(from: nil, readingOrderHrefs: hrefs) == nil)
        #expect(InkDisplayedPage.decode(from: [4, 0, 393, 1572], readingOrderHrefs: hrefs) == nil)
        #expect(InkDisplayedPage.decode(from: [4, 0, 393, 1572, 7], readingOrderHrefs: hrefs) == nil)
        #expect(InkDisplayedPage.decode(from: [4, 0, 0, 1572, "/OEBPS/chapter1.xhtml"], readingOrderHrefs: hrefs) == nil)
        #expect(InkDisplayedPage.decode(from: [4, 0, 393, 1572, "/other.xhtml"], readingOrderHrefs: hrefs) == nil)
    }

    @Test("The probe resolves the same page index as Readium's progression")
    func probedPageMatchesProgression() throws {
        let page = try #require(InkDisplayedPage.decode(
            from: [4, 786, 393, 1572, "/OEBPS/chapter1.xhtml"], readingOrderHrefs: hrefs
        ))
        let fromScroll = InkRenderedPagePagination.currentPageIndex(locatorProgression: nil, metrics: page.metrics)
        let fromLocator = InkRenderedPagePagination.currentPageIndex(locatorProgression: 0.5, metrics: page.metrics)
        #expect(fromScroll == 2)
        #expect(fromScroll == fromLocator)
    }

    // MARK: - Page source

    @Test("Uses the probed page, ignoring a late locator for another page")
    func prefersDisplayedPage() throws {
        let query = try #require(InkPageQuery.current(
            displayedHref: "OEBPS/chapter2.xhtml", awaitingDisplayedPage: false,
            locatorHref: "/OEBPS/chapter1.xhtml", locatorProgression: 0.75, locatorPosition: 3
        ))
        #expect(query == InkPageQuery(href: "OEBPS/chapter2.xhtml", progression: nil, position: nil))
    }

    @Test("Falls back to the locator until a page has been probed")
    func fallsBackToLocator() throws {
        let query = try #require(InkPageQuery.current(
            displayedHref: nil, awaitingDisplayedPage: false,
            locatorHref: "/OEBPS/chapter1.xhtml#x", locatorProgression: 0.25, locatorPosition: 2
        ))
        #expect(query == InkPageQuery(href: "OEBPS/chapter1.xhtml", progression: 0.25, position: 2))
        #expect(InkPageQuery.current(
            displayedHref: nil, awaitingDisplayedPage: false,
            locatorHref: nil, locatorProgression: nil, locatorPosition: nil
        ) == nil)
    }

    @Test("Shows no page while a turned page could not be probed yet")
    func awaitingShowsNothing() {
        #expect(InkPageQuery.current(
            displayedHref: "OEBPS/chapter1.xhtml", awaitingDisplayedPage: true,
            locatorHref: "OEBPS/chapter1.xhtml", locatorProgression: 0, locatorPosition: 1
        ) == nil)
    }
}
