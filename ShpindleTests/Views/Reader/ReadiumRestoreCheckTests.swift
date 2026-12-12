// Task 0056: a position is passed on only once the screen holds it.

import Testing
@testable import Shpindle

@Suite("ReadiumRestoreCheck")
struct ReadiumRestoreCheckTests {

    private static let href = "OEBPS/chapter1.xhtml"

    private func page(
        _ index: Int, of count: Int = 18, width: Double = 402, href: String = href
    ) -> InkDisplayedPage {
        InkDisplayedPage(href: href, metrics: InkRenderedPageMetrics(
            pageCount: count, scrollOffsetX: Double(index) * width,
            viewportWidth: width, scrollWidth: Double(count) * width))
    }

    private func isReached(_ progression: Double?, _ page: InkDisplayedPage) -> Bool {
        ReadiumRestoreCheck.isReached(
            href: Self.href, progression: progression, on: page, viewWidth: 402)
    }

    @Test("the page holding the progression is reached")
    func pageHoldingProgression() {
        #expect(isReached(0.30, page(5)))
        // A reported progression is a page start, rounded.
        #expect(isReached(0.2777, page(5)))
        #expect(isReached(1.0, page(17)))
    }

    @Test("the chapter start or a neighbouring page is not")
    func otherPages() {
        #expect(!isReached(0.30, page(0)))
        #expect(!isReached(0.30, page(4)))
        #expect(!isReached(0.30, page(6)))
    }

    @Test("another chapter, or a layout for another width, is not")
    func otherChapterOrWidth() {
        #expect(!isReached(0.30, page(5, href: "OEBPS/chapter2.xhtml")))
        #expect(!isReached(0.30, page(5, width: 874)))
    }

    @Test("without a progression the chapter is enough")
    func chapterOnly() {
        #expect(isReached(nil, page(0)))
        #expect(!isReached(nil, page(0, href: "OEBPS/chapter2.xhtml")))
    }
}
