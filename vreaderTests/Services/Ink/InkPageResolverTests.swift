// Purpose: Unit tests for §6 ink page anchor construction, exact progression
// resolution, position disambiguation, position fallback, clamping to nearest
// valid page, and non-destructive retention when `href` is missing (task 0023).

import Foundation
import Testing
@testable import vreader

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
}
