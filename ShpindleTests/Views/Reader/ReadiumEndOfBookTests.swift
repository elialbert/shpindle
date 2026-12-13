// Purpose: Task 0197 — which locations can be the end of a book: only those in the
// last reading-order item (so the last-screen script runs nowhere else).

#if canImport(UIKit)
import ReadiumShared
import Testing
@testable import Shpindle

@Suite("Readium end-of-book location (task 0197)")
struct ReadiumEndOfBookTests {
    private let order = [
        Link(href: "ch1.xhtml", mediaType: .xhtml),
        Link(href: "ch2.xhtml", mediaType: .xhtml),
    ]

    private func locator(_ href: String) throws -> ReadiumShared.Locator {
        ReadiumShared.Locator(href: try #require(RelativeURL(string: href)), mediaType: .xhtml)
    }

    @Test("Only the last reading-order item can hold the last screen")
    func lastItemOnly() throws {
        #expect(!ReadiumReaderCoordinator.isInLastItem(try locator("ch1.xhtml"), of: order))
        #expect(ReadiumReaderCoordinator.isInLastItem(try locator("ch2.xhtml"), of: order))
        #expect(!ReadiumReaderCoordinator.isInLastItem(try locator("ch2.xhtml"), of: []))
    }

    @Test("A single-item book is always in its last item")
    func singleItem() throws {
        #expect(ReadiumReaderCoordinator.isInLastItem(try locator("ch1.xhtml"), of: [order[0]]))
    }
}
#endif
