// Task 0182 (PR187 review #3/#4): the checks that tie a saved bookmark's text
// to its page, and a jump's correction to the page the jump landed on.
//
// @coordinates-with: ReadiumReaderCoordinator+Bookmarks.swift, ReadiumEPUBHost+Bookmarks.swift

import Testing
import Foundation
import ReadiumShared
@testable import Shpindle

@Suite("ReaderBookmark - page and resource guards")
struct ReaderBookmarkJumpGuardTests {
    private func at(_ href: String, _ progression: Double, _ total: Double) -> ReadiumShared.Locator {
        ReadiumShared.Locator(
            href: RelativeURL(path: href)!, mediaType: .xhtml,
            locations: .init(progression: progression, totalProgression: total))
    }

    @Test("same page: resource, progression and book progression all match")
    func samePage() {
        #expect(ReadiumReaderCoordinator.sameBookmarkPage(at("ch1.xhtml", 0.2, 0.1), at("ch1.xhtml", 0.2, 0.1)))
        #expect(!ReadiumReaderCoordinator.sameBookmarkPage(at("ch1.xhtml", 0.2, 0.1), at("ch1.xhtml", 0.3, 0.12)))
        #expect(!ReadiumReaderCoordinator.sameBookmarkPage(at("ch1.xhtml", 0.2, 0.1), at("ch2.xhtml", 0.2, 0.1)))
    }

    @Test("same resource: ignores a fragment and a different root, not a different file")
    func sameResource() {
        #expect(ReadiumReaderCoordinator.sameResource("OEBPS/ch1.xhtml", "ch1.xhtml"))
        #expect(ReadiumReaderCoordinator.sameResource("ch1.xhtml#p3", "ch1.xhtml"))
        #expect(!ReadiumReaderCoordinator.sameResource("ch1.xhtml", "ch2.xhtml"))
        #expect(!ReadiumReaderCoordinator.sameResource("ch1.xhtml", "xch1.xhtml"))
    }

    // MARK: - Task 0187

    private func quote(page: Double?, span: Double?) -> ReadAloudVisibleText {
        ReadAloudVisibleText(
            text: "First words", before: nil, source: .page, pageProgression: page, pageSpan: span)
    }

    @Test("text measured on a different page than the location is not saved with it")
    func textFromAnotherPageIsRejected() {
        let location = at("ch1.xhtml", 0.25, 0.1)
        #expect(ReadiumReaderCoordinator.textBelongs(quote(page: 0.25, span: 0.05), to: location))
        #expect(ReadiumReaderCoordinator.textBelongs(quote(page: 0.2500001, span: 0.05), to: location))
        // The next page's text while the location still names this one.
        #expect(!ReadiumReaderCoordinator.textBelongs(quote(page: 0.30, span: 0.05), to: location))
        #expect(!ReadiumReaderCoordinator.textBelongs(quote(page: 0.20, span: 0.05), to: location))
        // No page measurement (RTL, vertical, fallback text): nothing to contradict.
        #expect(ReadiumReaderCoordinator.textBelongs(quote(page: nil, span: nil), to: location))
        #expect(ReadiumReaderCoordinator.textBelongs(nil, to: location))
    }

    @Test("the first-text reply carries the page it was measured on")
    func firstTextReplyCarriesItsPage() {
        let parsed = ReadiumReaderCoordinator.parseFirstVisibleText(
            #"{"text":"Hello","before":"x","p":0.4,"s":0.1}"#)
        #expect(parsed?.pageProgression == 0.4)
        #expect(parsed?.pageSpan == 0.1)
        let plain = ReadiumReaderCoordinator.parseFirstVisibleText(#"{"text":"Hello","p":null,"s":null}"#)
        #expect(plain?.pageProgression == nil)
        #expect(plain?.pageSpan == nil)
    }

    @Test("the jump waits for the page that holds the target")
    func destinationReached() {
        let target = at("ch2.xhtml", 0.5, 0.3)
        let there: [String: ClosedRange<Double>] = ["ch2.xhtml": 0.45...0.55]
        // Still on the previous chapter (cross-chapter jump not reported yet).
        #expect(!ReadiumReaderCoordinator.bookmarkDestinationReached(
            target, location: at("ch1.xhtml", 0.9, 0.29), visible: ["ch1.xhtml": 0.85...1.0]))
        // Right chapter, old page (same-chapter jump not reported yet).
        #expect(!ReadiumReaderCoordinator.bookmarkDestinationReached(
            target, location: at("ch2.xhtml", 0.1, 0.2), visible: ["ch2.xhtml": 0.1...0.2]))
        #expect(ReadiumReaderCoordinator.bookmarkDestinationReached(
            target, location: at("ch2.xhtml", 0.45, 0.3), visible: there))
        // No viewport info: the resource is enough.
        #expect(ReadiumReaderCoordinator.bookmarkDestinationReached(
            target, location: at("ch2.xhtml", 0.1, 0.2), visible: nil))
        #expect(!ReadiumReaderCoordinator.bookmarkDestinationReached(target, location: nil, visible: there))
    }

    @Test("folding probe answers into ids")
    func foldsVisibleIds() async {
        let whole = UUID(), on = UUID(), off = UUID()
        var plan = ReadiumReaderCoordinator.BookmarkPagePlan()
        plan.wholePage = [whole]
        plan.candidates = [
            .init(id: on, href: "ch1.xhtml", progression: 0.9, quoteIndex: 0),
            .init(id: off, href: "ch1.xhtml", progression: 0.1, quoteIndex: 1),
        ]
        let ids = await ReadiumReaderCoordinator.bookmarkVisibleIds(
            plan: plan, results: [.onPage, .offPage], visible: ["ch1.xhtml": 0.0...0.2])
        #expect(ids == [whole, on])
    }
}
