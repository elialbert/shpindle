// Purpose: Feature #60 WI-9 — the "All books" section header with its
// sort-order dropdown. Mirrors the design `GridView`'s header block in
// `dev-docs/designs/shpindle-fidelity-v1/project/shpindle-library.jsx`:
// an 18pt Source Serif 4 "All books" title with a trailing
// label-plus-chevron sort affordance.
//
// Design-vs-reality note (rule 51): the design depicts this header
// inside `GridView` only, with a `Recent ⌄` dropdown label. The app's
// real sort model is `LibrarySortOrder` (Title / Date Added / Last
// Read) — the chevron opens a `Menu` over that real
// enum. The header is rendered above BOTH the grid and the list body
// (the pre-#60 toolbar sort control worked in both modes); reusing a
// DESIGNED component above the list is using designed UI, not
// inventing it. The dropdown label shows the active sort, not a fixed
// "Recent" string, so it reflects real state.
//
// @coordinates-with: LibraryView.swift, LibrarySortOrder.swift,
//   LibraryViewModel.swift, LibraryCardTokens.swift,
//   `dev-docs/designs/shpindle-fidelity-v1/project/shpindle-library.jsx`

import SwiftUI

/// The "All books" section header + sort-order dropdown — design
/// `GridView` header block.
struct LibrarySectionHeader: View {
    /// Two-way bound sort order — drives the dropdown label and the
    /// `LibraryViewModel`'s re-sort + persistence (bug #75).
    @Binding var sortOrder: LibrarySortOrder

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("All books")
                .font(LibraryCardTokens.serifTitleFont(
                    size: LibraryCardTokens.sectionHeaderFontSize
                ))
                .fontWeight(.semibold)
                .foregroundStyle(LibraryCardTokens.ink)
                .accessibilityAddTraits(.isHeader)

            Spacer(minLength: 0)

            sortMenu
        }
        // The row is at least as tall as the sort menu's 44pt hit frame, so the
        // frame never reaches into the Continue Reading rail above (task 0104).
        // The title and the sort label share a first-line baseline, and the
        // label sits at the top of its hit frame, so the title keeps a small
        // top inset instead of the ~10pt that centering it gave (task 0106).
        .padding(.horizontal, LibraryCardTokens.shellContentPadding)
    }

    /// The sort dropdown — design `Recent ⌄` affordance, wired to the
    /// app's `LibrarySortOrder`.
    private var sortMenu: some View {
        Menu {
            Picker("Sort By", selection: $sortOrder) {
                ForEach(LibrarySortOrder.allCases) { order in
                    Text(order.label).tag(order)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(sortOrder.label)
                    .font(.system(size: LibraryCardTokens.subtitleFontSize))
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(LibraryCardTokens.subText)
            // Hit region: a real >= 44x44pt frame (accessibility audit
            // [hitRegion]); the audit uses the layout frame, so padding tricks
            // that cancel out do not count. The header row grows to fit it.
            .frame(minWidth: 44, minHeight: 44, alignment: .topTrailing)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Sort books")
        .accessibilityIdentifier("sortPicker")
    }
}
