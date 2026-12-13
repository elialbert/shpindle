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

    @Test("same resource: ignores a fragment and a leading slash, not a different file or folder")
    func sameResource() {
        #expect(ReadiumReaderCoordinator.sameResource("ch1.xhtml#p3", "ch1.xhtml"))
        #expect(ReadiumReaderCoordinator.sameResource("/OEBPS/ch%201.xhtml", "OEBPS/ch 1.xhtml"))
        #expect(!ReadiumReaderCoordinator.sameResource("OEBPS/ch1.xhtml", "ch1.xhtml"))
        #expect(!ReadiumReaderCoordinator.sameResource("Part/ch1.xhtml", "ch1.xhtml"))
        #expect(!ReadiumReaderCoordinator.sameResource("ch1.xhtml", "ch2.xhtml"))
        #expect(!ReadiumReaderCoordinator.sameResource("ch1.xhtml", "xch1.xhtml"))
    }

    // MARK: - Task 0187

    private func quote(page: Double?, span: Double?, resource: String? = "/ch1.xhtml") -> ReadAloudVisibleText {
        ReadAloudVisibleText(
            text: "First words", before: nil, source: .page, pageProgression: page, pageSpan: span,
            resource: resource)
    }

    @Test("text measured on a different page than the location is stale")
    func textFromAnotherPageIsStale() {
        let location = at("ch1.xhtml", 0.25, 0.1)
        func pairing(_ text: ReadAloudVisibleText?) -> ReadiumReaderCoordinator.TextPairing {
            ReadiumReaderCoordinator.textPairing(text, with: location)
        }
        #expect(pairing(quote(page: 0.25, span: 0.05)) == .fresh)
        #expect(pairing(quote(page: 0.2500001, span: 0.05)) == .fresh)
        #expect(pairing(quote(page: 0.30, span: 0.05)) == .stale)
        #expect(pairing(quote(page: 0.20, span: 0.05)) == .stale)
        #expect(pairing(nil) == .fresh)
    }

    @Test("text from another chapter is stale even when the page numbers agree")
    func textFromAnotherChapterIsStale() {
        // Two single-page chapters: both at progression 0.
        let location = at("ch1.xhtml", 0, 0.1)
        #expect(ReadiumReaderCoordinator.textPairing(
            quote(page: 0, span: 1, resource: "/OEBPS/ch2.xhtml"), with: location) == .stale)
        #expect(ReadiumReaderCoordinator.textPairing(
            quote(page: 0, span: 1, resource: "/ch1.xhtml"), with: location) == .fresh)
    }

    @Test("same-named files in different folders are different resources")
    func sameNamedFilesInOtherFoldersAreStale() {
        let location = at("Part2/ch1.xhtml", 0, 0.1)
        #expect(ReadiumReaderCoordinator.textPairing(
            quote(page: 0, span: 1, resource: "/Part1/ch1.xhtml"), with: location) == .stale)
        #expect(ReadiumReaderCoordinator.textPairing(
            quote(page: 0, span: 1, resource: "/ch1.xhtml"), with: location) == .stale)
        #expect(ReadiumReaderCoordinator.textPairing(
            quote(page: 0, span: 1, resource: "/Part2/ch1.xhtml"), with: location) == .fresh)
        #expect(ReadiumReaderCoordinator.textPairing(
            quote(page: 0, span: 1, resource: "/Part%202/ch1.xhtml"), with: at("Part 2/ch1.xhtml", 0, 0.1)) == .fresh)
    }

    @Test("text without a page measurement is not attached")
    func unmeasuredTextIsUnverified() {
        let location = at("ch1.xhtml", 0.25, 0.1)
        #expect(ReadiumReaderCoordinator.textPairing(quote(page: nil, span: nil), with: location) == .unverified)
        #expect(ReadiumReaderCoordinator.textPairing(
            quote(page: nil, span: nil, resource: nil), with: location) == .unverified)
        // A different chapter is stale whatever the measurement.
        #expect(ReadiumReaderCoordinator.textPairing(
            quote(page: nil, span: nil, resource: "/ch2.xhtml"), with: location) == .stale)
    }

    @Test("the first-text reply carries the page it was measured on")
    func firstTextReplyCarriesItsPage() {
        let parsed = ReadiumReaderCoordinator.parseFirstVisibleText(
            #"{"text":"Hello","before":"x","p":0.4,"s":0.1,"u":"/a/ch1.xhtml"}"#)
        #expect(parsed?.resource == "/a/ch1.xhtml")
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
        // The previous page's upper boundary is the target's first line: not reached.
        let boundary = at("ch2.xhtml", 0.3, 0.2)
        #expect(!ReadiumReaderCoordinator.bookmarkDestinationReached(
            boundary, location: at("ch2.xhtml", 0.2, 0.15), visible: ["ch2.xhtml": 0.2...0.3]))
        #expect(ReadiumReaderCoordinator.bookmarkDestinationReached(
            boundary, location: at("ch2.xhtml", 0.3, 0.2), visible: ["ch2.xhtml": 0.3...0.4]))
        // The last page includes its upper bound.
        #expect(ReadiumReaderCoordinator.bookmarkDestinationReached(
            at("ch2.xhtml", 1.0, 0.5), location: at("ch2.xhtml", 0.9, 0.5), visible: ["ch2.xhtml": 0.9...1.0]))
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
