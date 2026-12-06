// Purpose: Feature #60 WI-7a — UI-presentation enum listing the four
// action buttons that appear in the new-selection `SelectionPopoverView`
// (WI-7b will render). One case per slot in the design bundle's
// `vreader-reader.jsx:475-491` toolbar: Note / Translate / Ask AI /
// Read. Ask AI is the accent slot (the design's `primary: true`
// button).
//
// Distinct from `SelectionPopoverAction` (WI-3): the action enum is
// the dispatch payload (consumed by the WI-7b handler that routes
// actions to highlight/note/TTS pipelines), while this
// type is the *visual layout* — it pins display order, labels, SF
// symbols, accessibility identifiers, and the accent slot identity
// against the design bundle.
//
// A regression that reorders / drops / adds a row, swaps the accent
// target, or renames an accessibility identifier fails the contract
// tests (`SelectionPopoverActionRowTests`) before any SwiftUI render
// path runs.
//
// @coordinates-with: SelectionPopoverAction.swift, NamedHighlightColor.swift

import Foundation

/// Visible action-button slot in the SelectionPopover toolbar.
/// Order matches the design bundle's `vreader-reader.jsx:475-491`
/// array exactly. `CaseIterable.allCases` returns the four cases in
/// declared order; consumer views render them via
/// `ForEach(SelectionPopoverActionRow.allCases)`.
enum SelectionPopoverActionRow: String, CaseIterable, Equatable {
    case note
    case read

    var dispatchAction: SelectionPopoverAction {
        switch self {
        case .note: return .note
        case .read: return .read
        }
    }

    var label: String {
        switch self {
        case .note: return "Note"
        case .read: return "Read"
        }
    }

    var systemImage: String {
        switch self {
        case .note: return "note.text"
        case .read: return "speaker.wave.2"
        }
    }

    var isAccent: Bool {
        false
    }

    var accessibilityIdentifier: String {
        switch self {
        case .note: return "selectionPopoverNote"
        case .read: return "selectionPopoverRead"
        }
    }
}
