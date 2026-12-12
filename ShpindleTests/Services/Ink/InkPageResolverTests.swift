// Purpose: Unit tests for §6 ink page anchor construction, exact progression
// resolution, position disambiguation, position fallback, clamping to nearest
// valid page, and non-destructive retention when `href` is missing (task 0023).

import Foundation
import Testing
@testable import Shpindle

@Suite("Ink page anchor & resolution fallback (task 0023)")
struct InkPageResolverTests {

    // MARK: - Anchor Construction

    @Test("Anchor builder requires href and progression in [0,1] and strips leading slash")
    func anchorConstructionValidation() throws {
        let valid = try InkAnchorBuilder.makeAnchor(
            href: "/OEBPS/chapter09.xhtml#sec2",
            progression: 0.4213,
            totalProgression: 0.5131,
            position: 212,
            textAfter: "Opening text of page"
        )
        #expect(valid.href == "OEBPS/chapter09.xhtml")
        #expect(valid.type == "application/xhtml+xml")
        #expect(valid.locations.progression == 0.4213)
        #expect(valid.locations.totalProgression == 0.5131)
        #expect(valid.locations.position == 212)
        #expect(valid.text?.after == "Opening text of page")

        // Missing progression rejected.
        #expect(throws: InkValidationError.self) {
            _ = try InkAnchorBuilder.makeAnchor(href: "OEBPS/ch1.xhtml", progression: nil)
        }
        // Out-of-range progression rejected.
        #expect(throws: InkValidationError.self) {
            _ = try InkAnchorBuilder.makeAnchor(href: "OEBPS/ch1.xhtml", progression: 1.2)
        }
        // Empty href rejected.
        #expect(throws: InkValidationError.self) {
            _ = try InkAnchorBuilder.makeAnchor(href: "", progression: 0.1)
        }
        // Scheme href rejected.
        #expect(throws: InkValidationError.self) {
            _ = try InkAnchorBuilder.makeAnchor(href: "https://example.com/ch1.xhtml", progression: 0.1)
        }
        // Position < 1 rejected.
        #expect(throws: InkValidationError.self) {
            _ = try InkAnchorBuilder.makeAnchor(href: "OEBPS/ch1.xhtml", progression: 0.1, position: 0)
        }
    }

    // MARK: - Resolution & Fallback (§6)

    @Test("Resolves exact href + progression match and disambiguates overlap by position")
    func exactProgressionAndPositionDisambiguation() throws {
        let hrefs = ["OEBPS/ch1.xhtml", "OEBPS/ch2.xhtml"]
        let pages: [String: [InkChapterPageSlice]] = [
            "OEBPS/ch1.xhtml": [
                InkChapterPageSlice(pageIndex: 0, startProgression: 0.0, endProgression: 0.5, positions: 1...1),
                InkChapterPageSlice(pageIndex: 1, startProgression: 0.5, endProgression: 1.0, positions: 2...2),
            ],
            // Overlapping boundary slices at 0.50 to test disambiguation via position.
            "OEBPS/ch2.xhtml": [
                InkChapterPageSlice(pageIndex: 0, startProgression: 0.0, endProgression: 0.55, positions: 10...10),
                InkChapterPageSlice(pageIndex: 1, startProgression: 0.45, endProgression: 1.0, positions: 11...11),
            ],
        ]

        let loc1 = try InkAnchorBuilder.makeAnchor(href: "OEBPS/ch1.xhtml", progression: 0.72, position: 2)
        #expect(
            InkPageResolver.resolve(locator: loc1, availableHrefs: hrefs, pagesByHref: pages)
                == .resolved(href: "OEBPS/ch1.xhtml", pageIndex: 1, fallback: .exactProgression)
        )

        let locOverlap = try InkAnchorBuilder.makeAnchor(href: "OEBPS/ch2.xhtml", progression: 0.50, position: 11)
        #expect(
            InkPageResolver.resolve(locator: locOverlap, availableHrefs: hrefs, pagesByHref: pages)
                == .resolved(href: "OEBPS/ch2.xhtml", pageIndex: 1, fallback: .positionDisambiguated)
        )
    }

    @Test("Falls back to locations.position when progression cannot resolve to an exact page")
    func fallbackToPositionWithinHref() throws {
        let hrefs = ["OEBPS/ch1.xhtml"]
        // Non-contiguous progression slices with a gap [0.30, 0.60) after reflow.
        let pages: [String: [InkChapterPageSlice]] = [
            "OEBPS/ch1.xhtml": [
                InkChapterPageSlice(pageIndex: 0, startProgression: 0.0, endProgression: 0.30, positions: 1...3),
                InkChapterPageSlice(pageIndex: 1, startProgression: 0.60, endProgression: 1.0, positions: 4...6),
            ],
        ]

        // Progression 0.42 is in the gap, but position 5 resolves directly to page 1.
        let locWithPos = try InkAnchorBuilder.makeAnchor(href: "OEBPS/ch1.xhtml", progression: 0.42, position: 5)
        #expect(
            InkPageResolver.resolve(locator: locWithPos, availableHrefs: hrefs, pagesByHref: pages)
                == .resolved(href: "OEBPS/ch1.xhtml", pageIndex: 1, fallback: .positionFallback)
        )
    }

    @Test("Clamps to nearest valid page (or page 0) when neither progression nor position matches")
    func clampToNearestValidPageFallback() throws {
        let hrefs = ["OEBPS/ch1.xhtml", "OEBPS/chEmpty.xhtml"]
        let pages: [String: [InkChapterPageSlice]] = [
            "OEBPS/ch1.xhtml": [
                InkChapterPageSlice(pageIndex: 0, startProgression: 0.10, endProgression: 0.30, positions: 1...1),
                InkChapterPageSlice(pageIndex: 1, startProgression: 0.70, endProgression: 0.90, positions: 2...2),
            ],
            "OEBPS/chEmpty.xhtml": [],
        ]

        // Closer to page 1 (0.65 vs 0.70) with unresolvable position 99 → snaps to page 1.
        let closerToPage1 = try InkAnchorBuilder.makeAnchor(href: "OEBPS/ch1.xhtml", progression: 0.65, position: 99)
        #expect(
            InkPageResolver.resolve(locator: closerToPage1, availableHrefs: hrefs, pagesByHref: pages)
                == .resolved(href: "OEBPS/ch1.xhtml", pageIndex: 1, fallback: .clampedNearestPage)
        )

        // Below first slice start (0.02 < 0.10) → clamps to page 0.
        let beforeFirst = try InkAnchorBuilder.makeAnchor(href: "OEBPS/ch1.xhtml", progression: 0.02)
        #expect(
            InkPageResolver.resolve(locator: beforeFirst, availableHrefs: hrefs, pagesByHref: pages)
                == .resolved(href: "OEBPS/ch1.xhtml", pageIndex: 0, fallback: .clampedNearestPage)
        )

        // Empty slice list → snaps to page 0.
        let emptyHrefLoc = try InkAnchorBuilder.makeAnchor(href: "OEBPS/chEmpty.xhtml", progression: 0.5)
        #expect(
            InkPageResolver.resolve(locator: emptyHrefLoc, availableHrefs: hrefs, pagesByHref: pages)
                == .resolved(href: "OEBPS/chEmpty.xhtml", pageIndex: 0, fallback: .clampedNearestPage)
        )
    }

    @Test("Missing href is never discarded — partitioned into unanchoredMissingHref")
    func missingHrefNonDestructiveRetention() throws {
        let locValid = try InkAnchorBuilder.makeAnchor(href: "OEBPS/ch1.xhtml", progression: 0.2)
        let locMissing = try InkAnchorBuilder.makeAnchor(href: "OEBPS/deleted-ch99.xhtml", progression: 0.5)

        let availableHrefs = ["OEBPS/ch1.xhtml"]
        let pagesByHref = ["OEBPS/ch1.xhtml": InkChapterPageSlice.uniformSlices(pageCount: 2)]

        #expect(
            InkPageResolver.resolve(locator: locMissing, availableHrefs: availableHrefs, pagesByHref: pagesByHref)
                == .missingHref(href: "OEBPS/deleted-ch99.xhtml")
        )

        let partition = InkPageResolver.partition(
            items: [locValid, locMissing],
            locatorOf: { $0 },
            currentHref: "OEBPS/ch1.xhtml",
            currentPageIndex: 0,
            availableHrefs: availableHrefs,
            pagesByHref: pagesByHref
        )
        #expect(partition.onCurrentPage == [locValid])
        #expect(partition.unanchoredMissingHref == [locMissing])
    }

    // MARK: - Rendered Screen Page Pagination (Finding #2)

    @Test("Finding #2: multiple rendered screen pages inside one publication position do not share ink")
    func renderedScreenPagesSeparateInkWithinSinglePublicationPosition() throws {
        // Chapter has ONLY ONE Readium publication position (pos 10 at prog 0.0),
        // yet renders into 4 distinct screen pages (vw=393, sw=1572).
        let href = "OEBPS/ch1.xhtml"
        let renderedMetrics: [String: InkRenderedPageMetrics] = [
            href: InkRenderedPageMetrics(pageCount: 4, scrollOffsetX: 0, viewportWidth: 393, scrollWidth: 1572)
        ]
        let pubPositions: [String: [InkPublicationPosition]] = [
            href: [InkPublicationPosition(position: 10, progression: 0.0)]
        ]

        let inkPage0 = try InkAnchorBuilder.makeAnchor(href: href, progression: 0.0, position: 10)
        let inkPage1 = try InkAnchorBuilder.makeAnchor(href: href, progression: 0.25, position: 10)
        let inkPage3 = try InkAnchorBuilder.makeAnchor(href: href, progression: 0.75, position: 10)
        let allInk = [inkPage0, inkPage1, inkPage3]

        // On screen page 0 (prog = 0.0): ONLY inkPage0 is visible.
        let onPage0 = InkRenderedPagePagination.resolveCurrentPageAndSlices(
            currentHref: href,
            locatorProgression: 0.0,
            locatorPosition: 10,
            renderedMetricsByHref: renderedMetrics,
            publicationPositionsByHref: pubPositions
        )
        #expect(onPage0.currentPageIndex == 0)
        let part0 = InkPageResolver.partition(
            items: allInk, locatorOf: { $0 },
            currentHref: href, currentPageIndex: onPage0.currentPageIndex,
            availableHrefs: [href], pagesByHref: onPage0.pagesByHref
        )
        #expect(part0.onCurrentPage == [inkPage0])

        // On screen page 1 (prog = 0.25): ONLY inkPage1 is visible (inkPage0 must NOT appear!).
        let onPage1 = InkRenderedPagePagination.resolveCurrentPageAndSlices(
            currentHref: href,
            locatorProgression: 0.25,
            locatorPosition: 10,
            renderedMetricsByHref: renderedMetrics,
            publicationPositionsByHref: pubPositions
        )
        #expect(onPage1.currentPageIndex == 1)
        let part1 = InkPageResolver.partition(
            items: allInk, locatorOf: { $0 },
            currentHref: href, currentPageIndex: onPage1.currentPageIndex,
            availableHrefs: [href], pagesByHref: onPage1.pagesByHref
        )
        #expect(part1.onCurrentPage == [inkPage1])

        // On screen page 2 (prog = 0.50): NO ink is visible.
        let onPage2 = InkRenderedPagePagination.resolveCurrentPageAndSlices(
            currentHref: href,
            locatorProgression: 0.50,
            locatorPosition: 10,
            renderedMetricsByHref: renderedMetrics,
            publicationPositionsByHref: pubPositions
        )
        #expect(onPage2.currentPageIndex == 2)
        let part2 = InkPageResolver.partition(
            items: allInk, locatorOf: { $0 },
            currentHref: href, currentPageIndex: onPage2.currentPageIndex,
            availableHrefs: [href], pagesByHref: onPage2.pagesByHref
        )
        #expect(part2.onCurrentPage.isEmpty)
    }

    @Test("Finding #2: rendered page slices stay accurate across rotation and font-size repagination")
    func renderedScreenPagesUpdateAcrossRotationAndFontChanges() throws {
        let href = "OEBPS/ch1.xhtml"
        // Ink authored on page 2 of a 6-page portrait chapter (progression = 2/6 = 0.3333...).
        let ink = try InkAnchorBuilder.makeAnchor(href: href, progression: 2.0 / 6.0, position: 10)

        // Portrait 18pt: 6 rendered pages -> resolves to page 2.
        let portrait = InkRenderedPagePagination.resolveCurrentPageAndSlices(
            currentHref: href,
            locatorProgression: 2.0 / 6.0,
            locatorPosition: 10,
            renderedMetricsByHref: [href: InkRenderedPageMetrics(pageCount: 6, scrollOffsetX: 786, viewportWidth: 393, scrollWidth: 2358)],
            publicationPositionsByHref: [:]
        )
        #expect(portrait.currentPageIndex == 2)
        #expect(
            InkPageResolver.resolve(locator: ink, availableHrefs: [href], pagesByHref: portrait.pagesByHref)
                == .resolved(href: href, pageIndex: 2, fallback: .exactProgression)
        )

        // Rotated to landscape: 4 rendered pages -> 0.3333 falls in [0.25, 0.50) -> page 1 only.
        let landscape = InkRenderedPagePagination.resolveCurrentPageAndSlices(
            currentHref: href,
            locatorProgression: 0.25,
            locatorPosition: 10,
            renderedMetricsByHref: [href: InkRenderedPageMetrics(pageCount: 4, scrollOffsetX: 852, viewportWidth: 852, scrollWidth: 3408)],
            publicationPositionsByHref: [:]
        )
        #expect(landscape.currentPageIndex == 1)
        #expect(
            InkPageResolver.resolve(locator: ink, availableHrefs: [href], pagesByHref: landscape.pagesByHref)
                == .resolved(href: href, pageIndex: 1, fallback: .exactProgression)
        )

        // Larger font size: 10 rendered pages -> 0.3333 falls in [0.30, 0.40) -> page 3 only.
        let largeFont = InkRenderedPagePagination.resolveCurrentPageAndSlices(
            currentHref: href,
            locatorProgression: 0.30,
            locatorPosition: 10,
            renderedMetricsByHref: [href: InkRenderedPageMetrics(pageCount: 10, scrollOffsetX: 1179, viewportWidth: 393, scrollWidth: 3930)],
            publicationPositionsByHref: [:]
        )
        #expect(largeFont.currentPageIndex == 3)
        #expect(
            InkPageResolver.resolve(locator: ink, availableHrefs: [href], pagesByHref: largeFont.pagesByHref)
                == .resolved(href: href, pageIndex: 3, fallback: .exactProgression)
        )
    }

    @Test("Finding #2: subpixel scrollWidth rounding matches Readium scrollX/scrollWidth without boundary drift")
    func subpixelScrollWidthBoundaryPrecisionAndJSDecoding() throws {
        // scrollWidth is 1px wider than 6 * 393 = 2358 -> Readium reports page 1 progression = 393/2359 < 1/6!
        let metricsPlus1 = try #require(InkRenderedPageMetrics.decode(from: [6, 393, 393, 2359]))
        #expect(metricsPlus1.pageCount == 6)
        #expect(InkRenderedPagePagination.currentPageIndex(locatorProgression: 393.0 / 2359.0, metrics: metricsPlus1) == 1)
        #expect(InkRenderedPagePagination.currentPageIndex(locatorProgression: 1965.0 / 2359.0, metrics: metricsPlus1) == 5)

        // scrollWidth is 1px narrower than 6 * 393 = 2358 -> last page maxScroll = 2357 - 393 = 1964.
        let metricsMinus1 = try #require(InkRenderedPageMetrics.decode(from: [6, 1964, 393, 2357]))
        #expect(InkRenderedPagePagination.currentPageIndex(locatorProgression: 1964.0 / 2357.0, metrics: metricsMinus1) == 5)
        // Nil progression falls back cleanly to scrollOffsetX / scrollWidth.
        #expect(InkRenderedPagePagination.currentPageIndex(locatorProgression: nil, metrics: metricsMinus1) == 5)

        // Invalid JS payloads are rejected cleanly.
        #expect(InkRenderedPageMetrics.decode(from: nil) == nil)
        #expect(InkRenderedPageMetrics.decode(from: [6, 0, 0, 2358]) == nil)
        #expect(InkRenderedPageMetrics.decode(from: [true, 0, 393, 2358]) == nil)
        #expect(InkRenderedPageMetrics.decode(from: [6, Double.nan, 393, 2358]) == nil)
    }
}
