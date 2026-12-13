// Purpose: Feature #60 WI-6c — row identity for the reader More-menu
// popover (`ReaderMorePopover`). Centralising the row contract here keeps
// the design's layout (order, divider, labels, icons,
// state-driven sub-detail, accessibility ids, notification routing)
// testable without depending on SwiftUI render machinery — the same
// pattern `ReaderChromeButton` uses for the top/bottom chrome.
//
// Design source:
// `dev-docs/designs/shpindle-fidelity-v1/project/shpindle-more.jsx`
// + `design-notes/reader-search-and-more-menu.md` §2
//
// Routing note: each row maps 1:1 to a `Notification.Name` the
// `ReaderMorePopover` posts and `ReaderContainerView` observes. The
// host-side effect each row triggers is modelled by
// `ReaderMoreMenuEffect` (feature #61 WI-3).

import Foundation

/// A row in the reader More-menu popover. `CaseIterable.allCases`
/// returns the rows in declared (top → bottom) order, matching
/// `shpindle-more.jsx`. `ReaderMorePopover` renders them via
/// `ForEach(ReaderMoreMenuRow.allCases)`, inserting the hairline
/// divider after `dividerAfter`.
enum ReaderMoreMenuRow: String, CaseIterable, Equatable {
    case readAloud
    case bookDetails
    case shareBook
    case exportAnnotations
    /// Task 0190.
    case reportProblem

    /// The row after which the design draws its single hairline divider,
    /// between Read aloud and the book-action cluster
    /// (Book details / Share / Export).
    static let dividerAfter: ReaderMoreMenuRow = .readAloud

    /// The runtime divider anchor: `dividerAfter` when it is visible,
    /// otherwise `nil` — without Read aloud only the book-action cluster
    /// remains, so there is nothing to separate.
    static func dividerAnchor(in rows: [ReaderMoreMenuRow]) -> ReaderMoreMenuRow? {
        rows.contains(dividerAfter) ? dividerAfter : nil
    }

    /// Notification posted on tap. `ReaderContainerView` observes all
    /// rows and runs the matching action. The popover does not thread
    /// closures — posting keeps it composable in one place.
    var notification: Notification.Name {
        switch self {
        case .readAloud:           return .readerMoreReadAloud
        case .bookDetails:         return .readerMoreBookDetails
        case .shareBook:           return .readerMoreShareBook
        case .exportAnnotations:   return .readerMoreExportAnnotations
        case .reportProblem:       return .readerMoreReportProblem
        }
    }

    /// The inverse of `notification` — resolves the row that posted a
    /// given More-menu notification, or `nil` for an unrelated name.
    /// `ReaderMoreMenuActionObservers` uses this to map an observed
    /// notification back to its row in one funnel.
    init?(notification: Notification.Name) {
        guard let match = Self.allCases.first(where: { $0.notification == notification }) else {
            return nil
        }
        self = match
    }

    // MARK: - Capability gating

    /// The rows `ReaderMorePopover` should render for a book whose
    /// reader engine advertises `capabilities`.
    ///
    /// The `Read aloud` row is gated on the active format's `.tts`
    /// capability (bug #176 / GH #602). Declared (top → bottom) order is
    /// preserved.
    ///
    /// - Parameter capabilities: the active format's capability set, or
    ///   `nil` for callers that don't supply one (previews / older
    ///   tests). A `nil` set yields every row.
    static func visibleRows(for capabilities: FormatCapabilities?) -> [ReaderMoreMenuRow] {
        allCases.filter { $0.isVisible(for: capabilities) }
    }

    /// Whether this row should be rendered for a book whose reader
    /// engine advertises `capabilities`. `.readAloud` is gated on `.tts`;
    /// every other row is always visible. A `nil` capability set keeps
    /// the row.
    func isVisible(for capabilities: FormatCapabilities?) -> Bool {
        switch self {
        case .readAloud:
            guard let caps = capabilities else { return true }
            return caps.contains(.tts)
        case .bookDetails, .shareBook, .exportAnnotations, .reportProblem:
            return true
        }
    }

    /// User-facing primary label. Matches the design bundle text.
    var label: String {
        switch self {
        case .readAloud:           return "Read aloud"
        case .bookDetails:         return "Book details"
        case .shareBook:           return "Share book"
        case .exportAnnotations:   return "Export annotations"
        case .reportProblem:       return "Report a problem"
        }
    }

    /// SF Symbol rendered in the row's leading icon chip. Mapped to
    /// the design's icon family: Volume → `speaker.wave.2`, Info → `info.circle`, Share → `square.and.arrow.up`,
    /// Download → `arrow.down.doc`.
    var systemImage: String {
        switch self {
        case .readAloud:           return "speaker.wave.2"
        case .bookDetails:         return "info.circle"
        case .shareBook:           return "square.and.arrow.up"
        case .exportAnnotations:   return "arrow.down.doc"
        case .reportProblem:       return "exclamationmark.bubble"
        }
    }

    /// Stable accessibility identifier for XCUITest + verify-cron
    /// snapshots. Stable contract — do not rename without updating
    /// every harness.
    var accessibilityIdentifier: String {
        switch self {
        case .readAloud:           return "readerMoreReadAloud"
        case .bookDetails:         return "readerMoreBookDetails"
        case .shareBook:           return "readerMoreShareBook"
        case .exportAnnotations:   return "readerMoreExportAnnotations"
        case .reportProblem:       return "readerMoreReportProblem"
        }
    }

    // MARK: - State-driven secondary text

    /// Secondary (sub-detail) line shown under the label, or `nil`
    /// when the row has none. Mirrors the design's `Row sub={...}`
    /// expressions in `shpindle-more.jsx`, which update with reader state.
    ///
    /// - Parameter ttsPlaying: whether read-aloud is currently speaking.
    func subDetail(ttsPlaying: Bool) -> String? {
        switch self {
        case .readAloud:
            return ttsPlaying
                ? "Playing \u{00b7} System voice"
                : "Start text-to-speech"
        case .bookDetails:
            return nil
        case .shareBook:
            return nil
        case .exportAnnotations:
            return "Markdown \u{00b7} JSON \u{00b7} Shpindle JSON"
        case .reportProblem:
            return "Send a note and recent logs"
        }
    }

    /// Whether the row is in its accent-tinted "active" state — the
    /// design lifts the icon chip to an accent tint for an active
    /// row. The only stateful row is Read aloud.
    func isActive(ttsPlaying: Bool) -> Bool {
        self == .readAloud && ttsPlaying
    }
}
