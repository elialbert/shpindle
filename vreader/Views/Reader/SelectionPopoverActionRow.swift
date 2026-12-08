// Purpose: The action buttons of `SelectionPopoverView`: display order,
// labels, SF symbols and accessibility identifiers. Distinct from
// `SelectionPopoverAction`, the dispatch payload. `Copy` came with task 0044, Look Up
// and Translate with task 0059.
//
// @coordinates-with: SelectionPopoverAction.swift, NamedHighlightColor.swift

import Foundation

/// Visible action-button slot in the SelectionPopover toolbar.
/// `CaseIterable.allCases` is the display order; a reader can pass a subset.
enum SelectionPopoverActionRow: String, CaseIterable, Equatable {
    case copy
    case note
    case read
    case lookUp
    case translate

    /// The system translation overlay needs iOS 17.4.
    static var isTranslationAvailable: Bool {
        if #available(iOS 17.4, *) { return true }
        return false
    }

    /// The buttons a reader shows. PDF has no Read; Translate is hidden where
    /// the system cannot present it.
    static func menu(
        readAloud: Bool, translation: Bool = isTranslationAvailable
    ) -> [SelectionPopoverActionRow] {
        allCases.filter { row in
            switch row {
            case .read: return readAloud
            case .translate: return translation
            case .copy, .note, .lookUp: return true
            }
        }
    }

    var dispatchAction: SelectionPopoverAction {
        switch self {
        case .copy: return .copy
        case .note: return .note
        case .read: return .read
        case .lookUp: return .lookUp
        case .translate: return .translate
        }
    }

    var label: String {
        switch self {
        case .copy: return "Copy"
        case .note: return "Note"
        case .read: return "Read"
        case .lookUp: return "Look Up"
        case .translate: return "Translate"
        }
    }

    var systemImage: String {
        switch self {
        case .copy: return "doc.on.doc"
        case .note: return "note.text"
        case .read: return "speaker.wave.2"
        case .lookUp: return "character.book.closed"
        case .translate: return "translate"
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
        case .lookUp: return "selectionPopoverLookUp"
        case .translate: return "selectionPopoverTranslate"
        }
    }
}
