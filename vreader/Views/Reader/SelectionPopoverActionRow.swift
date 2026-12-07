// Purpose: The action buttons of `SelectionPopoverView`: display order,
// labels, SF symbols and accessibility identifiers. Distinct from
// `SelectionPopoverAction`, the dispatch payload. `Copy` came with task 0044.
//
// @coordinates-with: SelectionPopoverAction.swift, NamedHighlightColor.swift

import Foundation

/// Visible action-button slot in the SelectionPopover toolbar.
/// `CaseIterable.allCases` is the display order; a reader can pass a subset.
enum SelectionPopoverActionRow: String, CaseIterable, Equatable {
    case copy
    case note
    case read

    var dispatchAction: SelectionPopoverAction {
        switch self {
        case .copy: return .copy
        case .note: return .note
        case .read: return .read
        }
    }

    var label: String {
        switch self {
        case .copy: return "Copy"
        case .note: return "Note"
        case .read: return "Read"
        }
    }

    var systemImage: String {
        switch self {
        case .copy: return "doc.on.doc"
        case .note: return "note.text"
        case .read: return "speaker.wave.2"
        }
    }

    var isAccent: Bool {
        false
    }

    var accessibilityIdentifier: String {
        switch self {
        case .copy: return "selectionPopoverCopy"
        case .note: return "selectionPopoverNote"
        case .read: return "selectionPopoverRead"
        }
    }
}
