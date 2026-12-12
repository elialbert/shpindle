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
// - Visibility: bookmarks in the chapter on screen; the page script decides
//   for quoted ones, progression against the visible range for the rest.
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
                guard let location = commander.currentLocation?() else { return nil }
                let text = await commander.pageFirstText?()
                return bookmarkLocator(at: location, text: text)
            },
            visibleIds: { bookmarks in
                guard let location = commander.currentLocation?() else { return [] }
                let current = location.href.string
                let chapter = ReaderBookmarkVisibility.inChapter(
                    bookmarks, currentHref: current, readingOrder: readingOrder())
                guard !chapter.isEmpty else { return [] }
                let quoted = chapter.filter { !($0.locator.textQuote ?? "").isEmpty }
                let results = await commander.bookmarkQuotesOnPage?(quoted.map {
                    ReadiumReaderCoordinator.BookmarkQuote(
                        quote: $0.locator.textQuote ?? "", before: $0.locator.textContextBefore,
                        progression: $0.locator.progression)
                }) ?? []
                var byId: [UUID: ReaderBookmarkVisibility.QuoteResult] = [:]
                for (record, result) in zip(quoted, results) { byId[record.bookmarkId] = result }
                let visible = commander.visibleProgressions?()?[current]
                return Set(chapter.filter {
                    ReaderBookmarkVisibility.isOnPage(
                        quote: byId[$0.bookmarkId], progression: $0.locator.progression, visible: visible)
                }.map(\.bookmarkId))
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
