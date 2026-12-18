import Testing
import Foundation
@testable import Shpindle

@Suite("ReaderPageMap")
struct ReaderPageMapTests {

    // MARK: PDF

    @Test func pdfMapsFractionToOneBasedPage() {
        let map = ReaderPageMap.pdf(totalPages: 5)
        #expect(map.count == 5)
        #expect(map.pageNumber(forFraction: 0) == 1)
        #expect(map.pageNumber(forFraction: 0.5) == 3)
        #expect(map.pageNumber(forFraction: 1) == 5)
        #expect(map.title(forFraction: 0.5) == "Page 3 of 5")
    }

    @Test func pdfPageToFractionMatchesProgressHelper() {
        let map = ReaderPageMap.pdf(totalPages: 5)
        guard case .jump(let fraction) = map.resolve(input: "4") else {
            Issue.record("expected jump"); return
        }
        #expect(PDFProgressHelper.pageForSeekValue(seekValue: fraction, totalPages: 5) == 3)
    }

    @Test func singlePagePDF() {
        let map = ReaderPageMap.pdf(totalPages: 1)
        #expect(map.title(forFraction: 0.7) == "Page 1 of 1")
        #expect(map.resolve(input: "1") == .jump(1))
    }

    @Test func emptyMapHasNoTitleAndRejectsInput() {
        let map = ReaderPageMap.pdf(totalPages: 0)
        #expect(map.count == 0)
        #expect(map.title(forFraction: 0.3) == nil)
        if case .invalid = map.resolve(input: "1") {} else { Issue.record("expected invalid") }
    }

    // MARK: Positions

    @Test func positionsUseLastPositionAtOrBeforeFraction() {
        let map = ReaderPageMap.positions(fractions: [0, 0.25, 0.5, 0.75])
        #expect(map.pageNumber(forFraction: 0) == 1)
        #expect(map.pageNumber(forFraction: 0.24) == 1)
        #expect(map.pageNumber(forFraction: 0.25) == 2)
        #expect(map.pageNumber(forFraction: 0.99) == 4)
        #expect(map.pageNumber(forFraction: -1) == 1)
        #expect(map.pageNumber(forFraction: 5) == 4)
    }

    @Test func positionsResolveToTheirFraction() {
        let map = ReaderPageMap.positions(fractions: [0, 0.25, 0.5, 0.75])
        #expect(map.resolve(input: "3") == .jump(0.5))
        #expect(map.resolve(input: " 2 ") == .jump(0.25))
    }

    @Test func positionsSortedAndNonFiniteDropped() {
        let map = ReaderPageMap.positions(fractions: [0.5, .nan, 0, 0.25])
        #expect(map.count == 3)
        #expect(map.resolve(input: "2") == .jump(0.25))
    }

    // MARK: Validation

    @Test func outOfRangeAndGarbageAreInvalid() {
        let map = ReaderPageMap.positions(fractions: [0, 0.5])
        for bad in ["0", "3", "-1", "", "  ", "abc", "1.5", "99999999999999999999"] {
            if case .invalid(let message) = map.resolve(input: bad) {
                #expect(!message.isEmpty)
            } else {
                Issue.record("expected invalid for \(bad)")
            }
        }
    }

    // MARK: Page list

    @Test func pageListMatchesLabelsCaseInsensitively() {
        let map = ReaderPageMap(entries: [
            .init(label: "i", fraction: 0),
            .init(label: "xii", fraction: 0.1),
            .init(label: "1", fraction: 0.2),
            .init(label: "2", fraction: 0.3),
        ], usesPrintLabels: true)
        #expect(map.resolve(input: "XII") == .jump(0.1))
        #expect(map.resolve(input: "2") == .jump(0.3))
        #expect(map.title(forFraction: 0.15) == "Page xii of 2")
        if case .invalid = map.resolve(input: "7") {} else { Issue.record("expected invalid") }
    }

    @Test func pageListBuildDistributesEntriesWithinResources() {
        // Two resources: A starts at 0, B starts at 0.5. A holds pages a,b; B holds c.
        let map = ReaderPageMap.pageList(
            items: [
                .init(label: "a", href: "A.xhtml"),
                .init(label: "b", href: "A.xhtml#p2"),
                .init(label: "c", href: "B.xhtml"),
                .init(label: "z", href: "missing.xhtml"),
            ],
            resourceStarts: ["A.xhtml": 0, "B.xhtml": 0.5],
            resourceOrder: ["A.xhtml", "B.xhtml"]
        )
        #expect(map.count == 3)
        #expect(map.resolve(input: "a") == .jump(0))
        #expect(map.resolve(input: "b") == .jump(0.25))
        #expect(map.resolve(input: "c") == .jump(0.5))
    }

    @Test func makeFallsBackToPositionsWithoutAUsablePageList() {
        let resources = [(href: "A", fractions: [0.0, 0.25]), (href: "B", fractions: [0.5, 0.75])]
        let none = ReaderPageMap.make(resources: resources, printPages: [])
        #expect(none.count == 4 && !none.usesPrintLabels)
        let unresolved = ReaderPageMap.make(
            resources: resources,
            printPages: [.init(label: "1", href: "X"), .init(label: "2", href: "Y")])
        #expect(unresolved.count == 4 && !unresolved.usesPrintLabels)
    }

    @Test func makeUsesPageListWhenItResolves() {
        let resources = [(href: "A", fractions: [0.0, 0.25]), (href: "B", fractions: [0.5, 0.75])]
        let map = ReaderPageMap.make(
            resources: resources,
            printPages: [.init(label: "iv", href: "A"), .init(label: "v", href: "B")])
        #expect(map.usesPrintLabels)
        #expect(map.resolve(input: "v") == .jump(0.5))
    }

    // MARK: Codable (disk cache)

    @Test func roundTripsThroughCache() throws {
        let map = ReaderPageMap.positions(fractions: [0, 0.5])
        let decoded = try JSONDecoder().decode(ReaderPageMap.self, from: JSONEncoder().encode(map))
        #expect(decoded == map)
    }

    // MARK: Task 0234

    @Test func fractionJustShortOfAPageStartReadsThatPage() {
        // Readium lands a hair before the position boundary after Go to page.
        let map = ReaderPageMap.positions(fractions: [0, 0.25, 0.5, 0.75])
        #expect(map.pageNumber(forFraction: 0.5 - 0.001) == 3)
        #expect(map.pageNumber(forFraction: 0.5 - 0.04) == 2)
    }

    @Test func printTitleUsesTheLastPagesLabelAsTheTotal() {
        let numeric = ReaderPageMap(entries: [
            .init(label: "i", fraction: 0), .init(label: "1", fraction: 0.2),
            .init(label: "300", fraction: 0.9),
        ], usesPrintLabels: true)
        #expect(numeric.title(forFraction: 0.3) == "Page 1 of 300")
        let roman = ReaderPageMap(entries: [
            .init(label: "i", fraction: 0), .init(label: "ii", fraction: 0.5),
        ], usesPrintLabels: true)
        #expect(roman.title(forFraction: 0.6) == "Page ii")
    }
}
