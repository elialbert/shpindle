// Purpose: Task 0182 — the Annotations sheet's Bookmarks chip lists the book's
// bookmarks (it used to be empty by design, which read as broken once the
// reader's bookmark button worked). Same rows and order as the Contents
// sheet's Bookmarks tab; a tap jumps like a bookmark jump there.
// Teammate bookmarks are never shown (TeamAnnotations fetches only highlights
// and notes), so picking a teammate shows none.
//
// @coordinates-with: HighlightsSheet.swift, TOCSheet.swift, TOCSheetRows.swift,
//   ReaderBookmarkController.swift

import SwiftUI

extension HighlightsSheet {

    /// The bookmarks the chip shows for `person`, in reading order.
    func shownBookmarks(person: TeamListPerson) -> [BookmarkRecord] {
        if case .teammate = person { return [] }
        return ReaderBookmarkController.sorted(bookmarks, spineHrefs: spineHrefs)
    }

    func bookmarkCount(person: TeamListPerson) -> Int {
        shownBookmarks(person: person).count
    }

    @ViewBuilder
    func bookmarkRows(_ shown: [BookmarkRecord], ahead: Bool = false) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, bookmark in
                aheadTagged(ahead) {
                    TOCBookmarkRow(
                        theme: theme,
                        preview: Self.bookmarkPreview(bookmark),
                        subtitle: bookmarkSubtitle(bookmark),
                        showsSeparator: index < shown.count - 1,
                        onTap: { jumpToBookmark(bookmark) }
                    )
                }
                .accessibilityIdentifier("highlightsBookmarkRow-\(bookmark.bookmarkId)")
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 24)
    }

    func jumpToBookmark(_ bookmark: BookmarkRecord) {
        onBookmarkJump(bookmark.locator)
        onDismiss()
    }

    static func bookmarkPreview(_ bookmark: BookmarkRecord) -> String {
        if let title = bookmark.title, !title.isEmpty { return title }
        if let quote = bookmark.locator.textQuote, !quote.isEmpty { return quote }
        return "Bookmark"
    }

    /// The card meta line (chapter · p. N), without repeating the title.
    private func bookmarkSubtitle(_ bookmark: BookmarkRecord) -> String {
        let preview = Self.bookmarkPreview(bookmark)
        var parts: [String] = []
        if let chapter = chapterTitle(for: bookmark.locator), chapter != preview { parts.append(chapter) }
        if let page = bookmark.locator.page, preview != "Page \(page + 1)" { parts.append("p. \(page + 1)") }
        parts.append(TOCSheet.bookmarkDateFormatter.string(from: bookmark.createdAt))
        return parts.joined(separator: " · ")
    }

    #if DEBUG
    func jumpToBookmarkForTesting(_ bookmark: BookmarkRecord) { onBookmarkJump(bookmark.locator) }
    #endif
}
