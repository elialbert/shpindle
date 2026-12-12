// Purpose: Feature #60 WI-6 — slot/button enums consumed declaratively
// by the reader chrome views (`ReaderTopChrome`, `ReaderBottomChrome`).
// Centralising the slot identity here keeps the design contract
// (order, accessibility ids, accent slot) testable without depending
// on SwiftUI render machinery.
//
// Design source:
// `dev-docs/designs/shpindle-fidelity-v1/project/shpindle-reader.jsx`
// — `ReaderTopChrome` + `ReaderBottomChrome` layouts.

import Foundation

/// Slot identity in the top reader chrome. `title` is technically not
/// a button (it's a label), but it occupies a named slot in the layout
/// so the slot enum keeps the layout-order contract in one place.
///
/// Layout order, left → right, per the #760 design supplement
/// (`design-notes/reader-search-and-more-menu.md` §1):
/// `← Library  |  Title  |  🔍 Search  📑 Bookmark  ⋯ More`.
/// WI-6a shipped this enum, WI-6b added `.search`.
enum ReaderTopChromeSlot: String, CaseIterable, Equatable {
    case back
    case title
    case search
    case bookmark
    case more

    var accessibilityIdentifier: String {
        switch self {
        case .back:     return "readerBackButton"
        case .title:    return "readerTitleLabel"
        case .search:   return "readerSearchButton"
        case .bookmark: return "readerBookmarkButton"
        case .more:     return "readerMoreButton"
        }
    }
}

/// Button identity in the bottom reader chrome toolbar: Contents, Notes, Draw, Display.
enum ReaderBottomChromeButton: String, CaseIterable, Equatable {
    case contents
    case notes
    case draw
    case display

    /// Accessibility identifier used by XCUITest + verify-cron
    /// snapshots. Stable contract.
    var accessibilityIdentifier: String {
        switch self {
        case .contents: return "readerContentsButton"
        case .notes:    return "readerNotesButton"
        case .draw:     return "readerDrawButton"
        case .display:  return "readerDisplayButton"
        }
    }

    var isAccent: Bool {
        false
    }
}
