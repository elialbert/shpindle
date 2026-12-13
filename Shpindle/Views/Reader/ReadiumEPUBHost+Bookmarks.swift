// Purpose: Task 0182 — the EPUB side of the reader's bookmark button: what to
// save for the page on screen, and which bookmarks are on it.
//
// Key decisions:
// - The saved locator is the chapter (OPF spine href, as highlights and the
//   position broadcast use), its progression and whole-book progression, and
//   the first words on the page with the text before them. The words make the
//   jump (Readium's text-quote `go(to:)`) and the filled icon follow the text
//   through a reflow, and they sync (booksync §6 `text.highlight`/`before`).
// - Only a page-sourced quote is saved: Readium's first-visible-element
//   fallback can begin on the previous page.
// - Visibility: bookmarks in every resource in the viewport (a fixed-layout
//   spread shows two; there a bookmark in a visible resource is on the page).
//   Reflowable: the page script decides for quoted ones in the probed
//   resource, progression against the visible range for the rest. The
//   filtering and script encoding run off the main actor
//   (`ReadiumReaderCoordinator.bookmarkPagePlan`).
// - The saved locator and its text come from the same page: the location is
//   read again after the text probe, and a page that moved meanwhile is
//   tried once more, then nothing is saved. Readium reports a page change
//   about 300 ms late, so two equal reads do not prove the text is from that
//   page: the text script also measures its own page, and it must be the
//   page of the location (task 0187).
//
// @coordinates-with: ReaderBookmarkController.swift,
//   ReadiumReaderCoordinator+Bookmarks.swift, ReadiumEPUBHost+Navigation.swift

#if canImport(UIKit)
import SwiftUI
import ReadiumShared

extension ReadiumEPUBHost {
    /// Characters of page text a bookmark keeps.
    static let bookmarkQuoteLength = ReadiumReaderCoordinator.bookmarkQuoteLength
    static let bookmarkBeforeLength = ReadiumReaderCoordinator.bookmarkBeforeLength

    /// The page this host shows, for the bookmark button.
    func bookmarkPage(readingOrder: @escaping @MainActor () -> [String]) -> ReaderBookmarkPage {
        let commander = navCommander
        return ReaderBookmarkPage(
            currentTarget: {
                for _ in 0..<2 {
                    guard let before = commander.currentLocation?() else { return nil }
                    let text = await commander.pageFirstText?()
                    guard let after = commander.currentLocation?() else { return nil }
                    guard ReadiumReaderCoordinator.sameBookmarkPage(before, after) else { continue }
                    switch ReadiumReaderCoordinator.textPairing(text, with: after) {
                    case .fresh: return bookmarkLocator(at: after, text: text)
                    case .unverified: return bookmarkLocator(at: after, text: nil)
                    case .stale: continue
                    }
                }
                return nil
            },
            visibleIds: { bookmarks in
                guard let location = commander.currentLocation?() else { return [] }
                let probed = location.href.string
                let ranges = commander.visibleProgressions?() ?? [:]
                let plan = await ReadiumReaderCoordinator.bookmarkPagePlan(
                    bookmarks, visibleHrefs: ranges.isEmpty ? [probed] : Array(ranges.keys),
                    probedHref: probed, readingOrder: readingOrder(),
                    fixedLayout: commander.isFixedLayout?() ?? false)
                var results: [ReaderBookmarkVisibility.QuoteResult] = []
                if let probe = plan.probe {
                    results = await commander.bookmarkQuotesOnPage?(probe) ?? []
                }
                let visible = commander.visibleProgressions?() ?? ranges
                return await ReadiumReaderCoordinator.bookmarkVisibleIds(
                    plan: plan, results: results, visible: visible)
            }
        )
    }

    /// The locator a bookmark on the page at `location` saves.
    func bookmarkLocator(at location: ReadiumShared.Locator, text: ReadAloudVisibleText?) -> Locator? {
        guard let chapter = currentShpindleLocator(from: location)?.href else { return nil }
        return Self.bookmarkLocator(fingerprint: fingerprint, chapterHref: chapter, at: location, text: text)
    }

    /// `bookmarkLocator(at:text:)` with the chapter href already normalized.
    static func bookmarkLocator(
        fingerprint: DocumentFingerprint, chapterHref: String,
        at location: ReadiumShared.Locator, text: ReadAloudVisibleText?
    ) -> Locator {
        let pageText = text?.source == .page ? text : nil
        let quote = pageText.map { String($0.text.prefix(bookmarkQuoteLength)) }
        let before = pageText?.before.map { String($0.suffix(bookmarkBeforeLength)) }
        return Locator(
            bookFingerprint: fingerprint, href: chapterHref,
            progression: location.locations.progression,
            totalProgression: location.locations.totalProgression,
            cfi: nil, page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: quote.flatMap { $0.isEmpty ? nil : $0 },
            textContextBefore: before.flatMap { $0.isEmpty ? nil : $0 },
            textContextAfter: nil
        ).repairedForCanonicalization()
    }
}
#endif
