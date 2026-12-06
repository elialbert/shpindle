// Purpose: Feature #60 WI-6c — row identity for the reader More-menu
// popover (`ReaderMorePopover`). Centralising the row contract here keeps
// the design's layout (order, divider, labels, icons, toggle vs tap,
// state-driven sub-detail, accessibility ids, notification routing)
// testable without depending on SwiftUI render machinery — the same
// pattern `ReaderChromeButton` uses for the top/bottom chrome.
//
// Design source:
// `dev-docs/designs/vreader-fidelity-v1/project/vreader-more.jsx`
// + `design-notes/reader-search-and-more-menu.md` §2
//
// Routing note: each row maps 1:1 to a `Notification.Name` the
// `ReaderMorePopover` posts and `ReaderContainerView` observes. The
// host-side effect each row triggers is modelled by
// `ReaderMoreMenuEffect` (feature #61 WI-3).

import Foundation

/// The trailing-edge control variant rendered for a row.
enum TrailingControl: Equatable, Sendable {
    /// An inline iOS-style toggle switch. Payload is the on/off value.
    case toggle(Bool)
    /// A trailing chevron — the standard tap-row affordance.
    case chevron
    /// No trailing accessory. Currently unused by any row, but kept as
    /// a deliberate variant so the design's "no trailing control"
    /// possibility remains expressible without re-shaping the enum.
    case none
}

/// A row in the reader More-menu popover. `CaseIterable.allCases`
/// returns the rows in declared (top → bottom) order, matching
/// `vreader-more.jsx`. `ReaderMorePopover` renders them via
/// `ForEach(ReaderMoreMenuRow.allCases)`, inserting the hairline
/// divider after `dividerAfter`.
enum ReaderMoreMenuRow: String, CaseIterable, Equatable {
    case readAloud
    case autoTurnPages
    case bookDetails
    case shareBook
    case exportAnnotations

    /// The row after which the design draws its single hairline divider,
    /// between the reading-mode cluster (Read aloud / Auto-turn) and the
    /// book-action cluster (Book details / Share / Export).
    static let dividerAfter: ReaderMoreMenuRow = .autoTurnPages

    /// The runtime divider anchor: `dividerAfter` when it is visible,
    /// otherwise the nearest visible row preceding the book-action
    /// cluster, then the first book-action row. Returns `nil` only when
    /// `rows` is empty, in which case the popover renders no rows anyway.
    static func dividerAnchor(in rows: [ReaderMoreMenuRow]) -> ReaderMoreMenuRow? {
        let preferred: [ReaderMoreMenuRow] = [
            .autoTurnPages, .readAloud,
            .bookDetails, .shareBook, .exportAnnotations
        ]
        return preferred.first(where: rows.contains)
    }

    /// Notification posted on tap. `ReaderContainerView` observes all
    /// rows and runs the matching action. The popover does not thread
    /// closures — posting keeps it composable in one place.
    var notification: Notification.Name {
        switch self {
        case .readAloud:           return .readerMoreReadAloud
        case .autoTurnPages:       return .readerMoreToggleAutoTurn
        case .bookDetails:         return .readerMoreBookDetails
        case .shareBook:           return .readerMoreShareBook
        case .exportAnnotations:   return .readerMoreExportAnnotations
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
        case .autoTurnPages, .bookDetails, .shareBook, .exportAnnotations:
            return true
        }
    }

    /// True iff the row is rendered as an inline iOS-style toggle.
    var isToggle: Bool {
        self == .autoTurnPages
    }

    /// Resolve the trailing-edge accessory variant for this row.
    /// `.autoTurnPages` keeps its single backing toggle. Every other
    /// row renders a tap-row chevron.
    ///
    /// - Parameter autoTurnOn: the auto-turn toggle's backing value.
    func trailingControl(autoTurnOn: Bool) -> TrailingControl {
        switch self {
        case .autoTurnPages:
            return .toggle(autoTurnOn)
        case .readAloud, .bookDetails, .shareBook, .exportAnnotations:
            return .chevron
        }
    }

    /// User-facing primary label. Matches the design bundle text.
    var label: String {
        switch self {
        case .readAloud:           return "Read aloud"
        case .autoTurnPages:       return "Auto-turn pages"
        case .bookDetails:         return "Book details"
        case .shareBook:           return "Share book"
        case .exportAnnotations:   return "Export annotations"
        }
    }

    /// SF Symbol rendered in the row's leading icon chip. Mapped to
    /// the design's icon family: Volume → `speaker.wave.2`, Timer →
    /// `timer`, Info → `info.circle`, Share → `square.and.arrow.up`,
    /// Download → `arrow.down.doc`.
    var systemImage: String {
        switch self {
        case .readAloud:           return "speaker.wave.2"
        case .autoTurnPages:       return "timer"
        case .bookDetails:         return "info.circle"
        case .shareBook:           return "square.and.arrow.up"
        case .exportAnnotations:   return "arrow.down.doc"
        }
    }

    /// Stable accessibility identifier for XCUITest + verify-cron
    /// snapshots. Stable contract — do not rename without updating
    /// every harness.
    var accessibilityIdentifier: String {
        switch self {
        case .readAloud:           return "readerMoreReadAloud"
        case .autoTurnPages:       return "readerMoreAutoTurn"
        case .bookDetails:         return "readerMoreBookDetails"
        case .shareBook:           return "readerMoreShareBook"
        case .exportAnnotations:   return "readerMoreExportAnnotations"
        }
    }

    // MARK: - State-driven secondary text

    /// Secondary (sub-detail) line shown under the label, or `nil`
    /// when the row has none. Mirrors the design's `Row sub={...}`
    /// expressions in `vreader-more.jsx`, which update with reader state.
    ///
    /// - Parameters:
    ///   - ttsPlaying: whether read-aloud is currently speaking.
    ///   - autoTurnOn: whether auto-page-turn is enabled.
    ///   - autoTurnInterval: the auto-turn interval in seconds. Used
    ///     only when `autoTurnOn` is true; rendered as a whole-second
    ///     integer clamped to the design's 1...60 range.
    func subDetail(
        ttsPlaying: Bool,
        autoTurnOn: Bool,
        autoTurnInterval: Double
    ) -> String? {
        switch self {
        case .readAloud:
            return ttsPlaying
                ? "Playing \u{00b7} System voice"
                : "Start text-to-speech"
        case .autoTurnPages:
            guard autoTurnOn else { return "Off" }
            let clamped = min(60, max(1, autoTurnInterval.rounded()))
            return "Every \(Int(clamped))s"
        case .bookDetails:
            return nil
        case .shareBook:
            return nil
        case .exportAnnotations:
            return "Markdown \u{00b7} JSON \u{00b7} VReader JSON"
        }
    }

    /// Whether the row is in its accent-tinted "active" state — the
    /// design lifts the icon chip to an accent tint for an active
    /// row. The stateful rows are Read aloud and Auto-turn.
    func isActive(ttsPlaying: Bool, autoTurnOn: Bool) -> Bool {
        switch self {
        case .readAloud:     return ttsPlaying
        case .autoTurnPages: return autoTurnOn
        case .bookDetails, .shareBook, .exportAnnotations:
            return false
        }
    }
}
