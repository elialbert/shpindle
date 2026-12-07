// Purpose: Feature #60 WI-9 — re-skinned Library nav bar. A row of
// circular pill buttons over the warm-paper shell, replacing the
// system `.navigationBar` toolbar `LibraryView` used pre-#60.
//
// Layout keeps 1 leading pill and at most 3 trailing pills:
//
//   [Settings]            [Search?] [Shpindex library] [More …]
//
// Cut-feature nav items (CloudKit sync indicator, OPDS catalogs) are
// omitted here without deleting their underlying features. Less-frequent
// library actions (Import Books, List/Grid toggle, Collections) live in
// the trailing "…" menu.
//
// @coordinates-with: LibraryView.swift, LibraryCardTokens.swift,
//   LibraryPillButton.swift, ShpindexLibraryEntry.swift

import SwiftUI

/// Re-skinned Library nav bar — a row of circular pill buttons.
struct LibraryNavBar: View {
    static let shpindexSystemImage = "books.vertical"
    static let shpindexAccessibilityLabel = "Shpindex library"
    static let shpindexAccessibilityIdentifier = "shpindexLibraryButton"
    static let moreMenuAccessibilityIdentifier = "libraryMoreMenuButton"

    /// Active library view mode — drives the grid/list toggle glyph.
    let viewMode: LibraryViewMode
    /// Whether the Search pill should be shown. False for an empty
    /// library — there is nothing to search, so the pill is omitted
    /// rather than left as a dead control.
    let isSearchEnabled: Bool

    let onSettings: () -> Void
    let onSearchToggle: () -> Void
    let onShpindexLibrary: () -> Void
    let onViewModeToggle: () -> Void
    let onCollections: () -> Void
    let onImport: () -> Void

    /// Accessibility identifiers of the top-level trailing controls in display order.
    var trailingItemIdentifiers: [String] {
        var ids: [String] = []
        if isSearchEnabled {
            ids.append("librarySearchToggleButton")
        }
        ids.append(Self.shpindexAccessibilityIdentifier)
        ids.append(Self.moreMenuAccessibilityIdentifier)
        return ids
    }

    /// Accessibility identifiers of actions grouped inside the More ("…") menu.
    var moreMenuItemIdentifiers: [String] {
        [
            "importBooksToolbarButton",
            "viewModeToggle",
            "collectionsToolbarButton",
        ]
    }

    var body: some View {
        HStack(spacing: LibraryCardTokens.navPillSpacing) {
            // Leading: Settings.
            LibraryPillButton(
                systemImage: "gearshape",
                accessibilityLabel: "Settings",
                accessibilityIdentifier: "settingsToolbarButton",
                action: onSettings
            )

            Spacer(minLength: 0)

            // Trailing group (at most 3 items): Search (when non-empty),
            // Shpindex library (always visible, signed in or signed out),
            // and the "…" menu for less-frequent library actions.
            if isSearchEnabled {
                LibraryPillButton(
                    systemImage: "magnifyingglass",
                    accessibilityLabel: "Search",
                    accessibilityIdentifier: "librarySearchToggleButton",
                    action: onSearchToggle
                )
            }
            LibraryPillButton(
                systemImage: Self.shpindexSystemImage,
                accessibilityLabel: Self.shpindexAccessibilityLabel,
                accessibilityIdentifier: Self.shpindexAccessibilityIdentifier,
                action: onShpindexLibrary
            )
            moreMenu
        }
        .padding(.horizontal, LibraryCardTokens.shellEdgePadding)
    }

    private var moreMenu: some View {
        Menu {
            Button(action: onImport) {
                Label("Import Books", systemImage: "plus")
            }
            .accessibilityIdentifier("importBooksToolbarButton")

            Button(action: onViewModeToggle) {
                Label(
                    viewMode == .grid ? "List View" : "Grid View",
                    systemImage: viewMode == .grid ? "list.bullet" : "square.grid.2x2"
                )
            }
            .accessibilityIdentifier("viewModeToggle")

            Button(action: onCollections) {
                Label("Collections", systemImage: "folder")
            }
            .accessibilityIdentifier("collectionsToolbarButton")
        } label: {
            LibraryPillLabel(systemImage: "ellipsis")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More")
        .accessibilityIdentifier(Self.moreMenuAccessibilityIdentifier)
    }
}
