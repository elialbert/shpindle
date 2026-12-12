// Task 0058: Readium's report of the page just opened must not replace the
// saved spot; a report of any other page must be passed on.

import Testing
import ReadiumShared
@testable import Shpindle

@Suite("ReadiumOpenedPage")
struct ReadiumOpenedPageTests {

    private let opened = ReadiumReaderCoordinator.OpenedPage(
        href: InkAnchorBuilder.normalizeHref("OEBPS/chapter1.xhtml"), page: 5, pageCount: 18)

    private func isReported(_ progression: Double?, href: String = "OEBPS/chapter1.xhtml") throws -> Bool {
        let url = try #require(AnyURL(string: href))
        return opened.isReported(by: Locator(
            href: url, mediaType: .xhtml,
            locations: .init(progression: progression)))
    }

    @Test("the start of the opened page is that page")
    func openedPageStart() throws {
        #expect(try isReported(5.0 / 18.0))
    }

    @Test("the pages either side are not")
    func neighbours() throws {
        #expect(try !isReported(4.0 / 18.0))
        #expect(try !isReported(6.0 / 18.0))
    }

    @Test("another chapter or no progression is not")
    func otherChapterOrUnknown() throws {
        #expect(try !isReported(5.0 / 18.0, href: "OEBPS/chapter2.xhtml"))
        #expect(try !isReported(nil))
    }
}
