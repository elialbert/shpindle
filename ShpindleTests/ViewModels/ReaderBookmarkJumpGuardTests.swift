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
}
