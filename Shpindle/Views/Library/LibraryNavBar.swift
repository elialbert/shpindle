// Purpose: Feature #60 WI-9 — re-skinned Library nav bar. A row of
// circular pill buttons over the warm-paper shell, replacing the
// system `.navigationBar` toolbar `LibraryView` used pre-#60.
//
// Layout keeps 1 leading pill, the decorative spool mark right beside
// it, and at most 3 trailing pills:
//
//   [Settings] [spool]    [Search?] [Updates?] [Shpindex library] [More …]
//
// The spool is a plain, non-interactive image (hidden from VoiceOver) the
// same height as a pill. The trailing "…" menu holds less-frequent actions.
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
    /// Asset-catalogue name of the decorative spool mark.
    static let markAssetName = "LibraryMark"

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
    let onImport: () -> Void
    /// Task 0219: unread count on the Updates bell. The bell shows only when `onUpdates` is set.
    var unreadUpdates: Int = 0
    var onUpdates: (() -> Void)?

    static let updatesAccessibilityIdentifier = "updatesBellButton"

    static func updatesAccessibilityLabel(unread: Int) -> String {
        unread == 0 ? "Updates" : "Updates, \(unread) unread"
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

            // Decoration only: no action, hidden from VoiceOver. A plain
            // view so chrome-dimming modifiers can apply to it.
            Image(Self.markAssetName)
                .resizable()
                .scaledToFit()
                .frame(
                    width: LibraryCardTokens.navPillSize,
                    height: LibraryCardTokens.navPillSize
                )
                .accessibilityHidden(true)
                .accessibilityIdentifier("libraryMark")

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
            if let onUpdates {
                Button(action: onUpdates) {
                    LibraryPillLabel(systemImage: unreadUpdates == 0 ? "bell" : "bell.fill")
                        .overlay(alignment: .topTrailing) { updatesBadge }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Self.updatesAccessibilityLabel(unread: unreadUpdates))
                .accessibilityIdentifier(Self.updatesAccessibilityIdentifier)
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

    @ViewBuilder
    private var updatesBadge: some View {
        if unreadUpdates > 0 {
            Text(unreadUpdates > 99 ? "99+" : "\(unreadUpdates)")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .frame(minWidth: 18, minHeight: 18)
                .background(Capsule().fill(Color.red))
                .offset(x: 6, y: -4)
                .accessibilityHidden(true)
                .accessibilityIdentifier("updatesBadge")
        }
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
        } label: {
            LibraryPillLabel(systemImage: "ellipsis")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More")
        .accessibilityIdentifier(Self.moreMenuAccessibilityIdentifier)
    }
}
