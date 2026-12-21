// Purpose: Shared top reader chrome, drawn over the page (task 0042).
//
// Layout mirrors `dev-docs/designs/shpindle-fidelity-v1/project/shpindle-reader.jsx`
// `ReaderTopChrome` + the #760 design supplement
// (`design-notes/reader-search-and-more-menu.md`):
//
//   ← Library  |  Title  |  🔍  📑  ⋯
//
// The shed actions (Contents / Notes / Display) move to
// `ReaderBottomChrome`. The ⋯ More button toggles the anchored
// `ReaderMorePopover` (Feature #60 WI-6c) via its `onMore` closure;
// `moreActive` draws the design's backdrop tint while it is open.
//
// @coordinates-with: ReaderBottomChrome.swift, ReaderChromeButton.swift,
//   ReaderThemeV2.swift, ReaderSafeAreaResolver.swift,
//   ReaderMorePopover.swift, ReaderContainerView+Sheets.swift
//   (composition site)

import SwiftUI

extension View {
    /// Preserve the chrome's own layout while it fades. Hidden controls are inert.
    func readerChromeVisible(_ visible: Bool) -> some View {
        hidden()
            .accessibilityHidden(true)
            .allowsHitTesting(false)
            .overlay {
                if visible {
                    self.transition(ReaderChromeTiming.transition)
                }
            }
            .animation(ReaderChromeTiming.animation, value: visible)
    }
}

extension ReaderThemeV2 {
    var readerChromeBackground: Color {
        Color(chromeColor.withAlphaComponent(1))
    }
}

/// Shared animation timing and transition for reader chrome overlays so top
/// chrome, bottom chrome, and `.statusBarHidden` fade in and out together
/// from a single state change and animation transaction (task 0011).
enum ReaderChromeTiming {
    /// Matches iOS's ~0.25s status-bar fade duration.
    static let duration: Double = 0.25
    static var animation: Animation { .easeInOut(duration: duration) }
    /// Pure opacity fade: chrome fades in place in lockstep with the status
    /// bar instead of translating a full-screen-height `Spacer` container
    /// off-screen or sliding across the Dynamic Island.
    static var transition: AnyTransition { .opacity }
}

/// Re-skinned top reader chrome (Feature #60 WI-6b). Composed once,
/// format-agnostic, in `ReaderContainerView`'s chrome overlay.
struct ReaderTopChrome: View {
    static let controlsHeight: CGFloat = 36
    static let bottomPadding: CGFloat = 4

    /// Visual-identity-v2 theme tokens for the active book.
    let theme: ReaderThemeV2
    let topSafeArea: CGFloat
    /// Book title shown in the centered italic label.
    let title: String
    /// Whether the current reading position carries a bookmark — drives
    /// the filled vs. outline bookmark glyph. WI-6b callers pass `false`
    /// (the bookmark button posts a fire-and-forget request); wiring the
    /// live filled state is a tracked follow-up.
    let bookmarked: Bool
    /// Whether the ⋯ More control is the active popover anchor — draws
    /// the 6 % backdrop tint from the design.
    let moreActive: Bool
    let onBack: () -> Void
    let onSearch: () -> Void
    let onBookmark: () -> Void
    let onMore: () -> Void
    /// Task 0247: set while the book is visited from an Updates note: "Back to Updates" takes the
    /// title's place in the bar (never over the page's text).
    var onBackToUpdates: (() -> Void)?

    init(
        theme: ReaderThemeV2,
        topSafeArea: CGFloat,
        title: String,
        bookmarked: Bool,
        moreActive: Bool,
        onBack: @escaping () -> Void,
        onSearch: @escaping () -> Void,
        onBookmark: @escaping () -> Void,
        onMore: @escaping () -> Void,
        onBackToUpdates: (() -> Void)? = nil
    ) {
        self.theme = theme
        self.topSafeArea = topSafeArea
        self.title = title
        self.bookmarked = bookmarked
        self.moreActive = moreActive
        self.onBack = onBack
        self.onSearch = onSearch
        self.onBookmark = onBookmark
        self.onMore = onMore
        self.onBackToUpdates = onBackToUpdates
    }

    var body: some View {
        VStack(spacing: 0) {
            // Keep the status-bar floor when visibility changes on phones
            // where the status bar is the only top safe-area obstruction.
            Color.clear.frame(height: max(24, topSafeArea))

            HStack(spacing: 0) {
                backButton
                Group {
                    if let onBackToUpdates {
                        ReaderVisitBackButton(theme: theme, action: onBackToUpdates)
                    } else {
                        titleLabel
                    }
                }
                .frame(maxWidth: .infinity)
                trailingButtons
            }
            .padding(.horizontal, 14)
            .padding(.bottom, Self.bottomPadding)
            .overlay(alignment: .bottom) {
                Color(theme.ruleColor).frame(height: 0.5)
            }
        }
        .background(theme.readerChromeBackground, ignoresSafeAreaEdges: [.top, .horizontal])
    }

    // MARK: - Back button

    private var backButton: some View {
        Button(action: onBack) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                Text("Library")
                    .font(.system(size: 15, weight: .medium))
            }
            .foregroundStyle(Color(theme.accentColor))
            .padding(.vertical, 6)
            .padding(.trailing, 8)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Back to library")
        .accessibilityIdentifier(ReaderTopChromeSlot.back.accessibilityIdentifier)
    }

    // MARK: - Title

    private var titleLabel: some View {
        Text(title)
            .font(Font(ReaderTypography.body(for: .sourceSerif4, size: 14)))
            .fontWeight(.semibold)
            .italic()
            .foregroundStyle(Color(theme.inkColor))
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 8)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(ReaderTopChromeSlot.title.accessibilityIdentifier)
    }

    // MARK: - Trailing icon buttons

    private var trailingButtons: some View {
        HStack(spacing: 0) {
            iconButton(
                systemName: "magnifyingglass",
                size: 18,
                tint: Color(theme.inkColor),
                label: "Search in book",
                slot: .search,
                action: onSearch
            )
            iconButton(
                systemName: bookmarked ? "bookmark.fill" : "bookmark",
                size: 18,
                tint: bookmarked ? Color(theme.accentColor) : Color(theme.inkColor),
                label: bookmarked ? "Remove bookmark" : "Add bookmark",
                slot: .bookmark,
                action: onBookmark
            )
            iconButton(
                systemName: "ellipsis",
                size: 20,
                tint: Color(theme.inkColor),
                label: "More",
                slot: .more,
                action: onMore,
                activeBackground: moreActive
            )
        }
    }

    /// A 36×36 circular chrome icon button matching the design's
    /// `iconBtnStyle`. `activeBackground` paints the design's faint
    /// backdrop tint (used by ⋯ while its popover is open).
    private func iconButton(
        systemName: String,
        size: CGFloat,
        tint: Color,
        label: String,
        slot: ReaderTopChromeSlot,
        action: @escaping () -> Void,
        activeBackground: Bool = false
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size, weight: .regular))
                .foregroundStyle(tint)
                .frame(width: 36, height: Self.controlsHeight)
                .background {
                    if activeBackground {
                        Circle().fill(
                            theme.isDark
                                ? Color.white.opacity(0.08)
                                : Color.black.opacity(0.06)
                        )
                    }
                }
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier(slot.accessibilityIdentifier)
    }
}
