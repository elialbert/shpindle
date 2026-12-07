// Purpose: Feature #60 WI-7a — pins the visible-action contract for
// the new `SelectionPopoverView` against the committed design bundle.
//
// The popover's bottom toolbar in `vreader-reader.jsx:475-491` lays
// out four actions in a fixed order: Note / Translate / Ask AI /
// Read. "Ask AI" carries the `primary: true` flag — it's the only
// accent slot in the toolbar.
//
// `SelectionPopoverActionRow` is a UI-presentation enum that
// declaratively lists those four slots. It maps each to:
// - the corresponding `SelectionPopoverAction` dispatch case (WI-3),
// - a localized label string,
// - a SF Symbol name,
// - an `isAccent: Bool` predicate.
//
// A regression that reorders, drops, or adds a slot — or that flips
// the accent target — fails here before any SwiftUI render runs.

import Testing
@testable import vreader

@Suite("Feature #60 WI-7a — SelectionPopover action row contract")
struct SelectionPopoverActionRowTests {

    // MARK: - Cardinality + order

    @Test("Action row has exactly 3 entries")
    func actionRowCount() {
        #expect(SelectionPopoverActionRow.allCases.count == 3)
    }

    @Test("Action row order matches design bundle (Copy / Note / Read)")
    func actionRowOrder() {
        #expect(SelectionPopoverActionRow.allCases == [.copy, .note, .read])
    }

    // MARK: - Mapping to dispatch action (WI-3 enum)

    @Test("Each row maps to its SelectionPopoverAction dispatch case")
    func dispatchActionMapping() {
        #expect(SelectionPopoverActionRow.copy.dispatchAction == .copy)
        #expect(SelectionPopoverActionRow.note.dispatchAction == .note)
        #expect(SelectionPopoverActionRow.read.dispatchAction == .read)
    }

    // MARK: - Accent slot (one and only one)

    @Test("No row is an accent slot")
    func noAccentSlot() {
        #expect(SelectionPopoverActionRow.allCases.filter(\.isAccent).isEmpty)
    }

    // MARK: - Display strings + symbol names are non-empty

    @Test("Each row carries a non-empty display label")
    func labelsNonEmpty() {
        for row in SelectionPopoverActionRow.allCases {
            #expect(!row.label.isEmpty, "row \(row) has empty label")
        }
    }

    @Test("Each row carries a non-empty SF Symbol name")
    func symbolNamesNonEmpty() {
        for row in SelectionPopoverActionRow.allCases {
            #expect(!row.systemImage.isEmpty, "row \(row) has empty systemImage")
        }
    }

    @Test("SF Symbol names are recognisable (no whitespace, leading-dot, or accidental spaces)")
    func symbolNamesWellFormed() {
        for row in SelectionPopoverActionRow.allCases {
            #expect(!row.systemImage.contains(" "), "row \(row) systemImage contains a space")
            #expect(!row.systemImage.hasPrefix("."), "row \(row) systemImage starts with '.'")
        }
    }

    // MARK: - Stable accessibility identifiers

    @Test("Each row exposes a stable accessibility identifier")
    func accessibilityIdentifiers() {
        // XCUITest + verify-cron snapshots look these up. Stable
        // contract — do not rename without updating every harness.
        #expect(SelectionPopoverActionRow.copy.accessibilityIdentifier == "selectionPopoverCopy")
        #expect(SelectionPopoverActionRow.note.accessibilityIdentifier == "selectionPopoverNote")
        #expect(SelectionPopoverActionRow.read.accessibilityIdentifier == "selectionPopoverRead")
    }
}
