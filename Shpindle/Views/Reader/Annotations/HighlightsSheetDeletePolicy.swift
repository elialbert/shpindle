// Purpose: Task 0014 — pure delete-policy decisions for `HighlightsSheet` rows:
// decides what a row's delete action targets (remove highlight vs clear only
// the highlight's note in the Notes filter vs remove standalone note) and
// whether confirmation is required (only when user-authored text would be lost).
//
// @coordinates-with: HighlightsSheet.swift, HighlightsSheet+Delete.swift,
//   NotesActionMenu.swift, AnnotationStreamItem.swift

import Foundation

/// What deleting a row in `HighlightsSheet` actually removes.
enum HighlightsSheetDeleteTarget: Equatable, Sendable {
    /// Hard-delete the entire highlight (All / Highlights filters).
    case removeHighlight
    /// Clear only the highlight's note (`note = nil`), keeping the highlight
    /// (Notes filter on a highlight-backed note).
    case clearHighlightNote
    /// Hard-delete a standalone `AnnotationNote`.
    case removeStandaloneAnnotation
}

/// Pure delete policy for `HighlightsSheet` rows.
enum HighlightsSheetDeletePolicy {

    /// True when the item carries non-empty user-authored note text.
    static func hasNoteText(_ item: AnnotationStreamItem) -> Bool {
        switch item {
        case .highlight(let record):
            return !(record.note ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty
        case .standalone(let record):
            return !record.content
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty
        }
    }

    /// Resolves what deleting `item` under `filter` removes.
    /// In `.notes`, deleting a highlight-backed note deletes ONLY the note and
    /// keeps the highlight; in `.all` / `.highlights`, it removes the whole
    /// highlight. Standalone notes are always removed outright.
    static func target(
        for item: AnnotationStreamItem,
        filter: HighlightsSheetFilter
    ) -> HighlightsSheetDeleteTarget {
        switch item {
        case .highlight:
            return filter == .notes ? .clearHighlightNote : .removeHighlight
        case .standalone:
            return .removeStandaloneAnnotation
        }
    }

    /// Confirm only when user-authored text would be lost:
    /// - Highlight without note → `false` (immediate removal).
    /// - Highlight with note (removing highlight or deleting note) → `true`.
    /// - Standalone note → `true`.
    static func requiresConfirmation(
        for item: AnnotationStreamItem,
        filter: HighlightsSheetFilter
    ) -> Bool {
        switch item {
        case .highlight:
            return hasNoteText(item)
        case .standalone:
            return true
        }
    }
}
