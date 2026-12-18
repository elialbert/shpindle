// Purpose: Feature #60 WI-9 — the "Continue reading" horizontal rail.
// Mirrors the design `LibraryScreen`'s continue-reading block from
// `dev-docs/designs/shpindle-fidelity-v1/project/shpindle-library.jsx`:
// an 18pt Source Serif 4 section header, then a horizontally-scrolling
// row of `LibraryContinueCard`s.
//
// Design-vs-reality note: the design's trailing "See all" was a static
// label with no destination. It looked tappable and did nothing, so
// it is not rendered (task 0234).
//
// Key decisions:
// - The design caps the rail at the first 5 cards (`recent.slice(0,5)`);
//   this view applies the same cap.
// - The rail is mounted by the parent only when
//   `LibraryContainerModel.showsContinueReadingRail` is true and the
//   in-progress set is non-empty — so this view always renders ≥1 card.
//
// @coordinates-with: LibraryView.swift, LibraryContinueCard.swift,
//   LibraryContainerModel.swift, LibraryCardTokens.swift,
//   `dev-docs/designs/shpindle-fidelity-v1/project/shpindle-library.jsx`

import SwiftUI

/// The "Continue reading" horizontal rail — design `LibraryScreen`
/// continue-reading block.
struct ContinueReadingRail: View {
    /// In-progress books for the rail. The parent passes the already-
    /// filtered set; this view caps it at the design's first 5.
    let books: [LibraryBookItem]
    /// Bumped by the parent when a custom cover changes.
    var coverVersion: Int = 0
    let onOpen: (LibraryBookItem) -> Void

    /// Design caps the rail at the first 5 cards (`recent.slice(0, 5)`).
    private static let maxCards = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            railScroll
        }
        .padding(.bottom, 24)
        // A container element, so the identifier names the whole rail frame
        // (UI tests compare it with the sort header below).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("continueReadingRail")
    }

    // MARK: - Header

    /// The `Continue reading` title.
    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Continue reading")
                .font(LibraryCardTokens.serifTitleFont(
                    size: LibraryCardTokens.sectionHeaderFontSize
                ))
                .fontWeight(.semibold)
                .foregroundStyle(LibraryCardTokens.ink)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, LibraryCardTokens.shellContentPadding)
        .padding(.bottom, 10)
    }

    // MARK: - Rail

    private var railScroll: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(
                alignment: .top,
                spacing: LibraryCardTokens.continueRailSpacing
            ) {
                ForEach(books.prefix(Self.maxCards)) { book in
                    LibraryContinueCard(
                        book: book,
                        coverVersion: coverVersion,
                        onOpen: onOpen
                    )
                }
            }
            .padding(.horizontal, LibraryCardTokens.shellContentPadding)
        }
    }
}
