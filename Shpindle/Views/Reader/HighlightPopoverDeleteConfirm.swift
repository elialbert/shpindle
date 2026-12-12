// Purpose: Feature #64 WI-4 — `HighlightPopoverDeleteConfirm`, the inline
// delete-confirmation sub-state of the unified highlight-action popover.
//
// Replaces the color + action rows in place when the card's `mode` is
// `.confirmingDelete`. Split into its own file from
// `HighlightActionCardSubviews.swift` to keep both files under the ~300-line
// guideline.
//
// Layout pinned to `dev-docs/designs/shpindle-fidelity-v1/project/
// shpindle-highlight-popover.jsx` (`HPDeleteConfirm`).
//
// @coordinates-with: HighlightActionCardView.swift, HighlightActionCardSubviews.swift,
//   HighlightPopoverAction.swift, ReaderThemeV2.swift

#if canImport(UIKit)
import SwiftUI
import UIKit

/// Inline delete-confirmation — replaces the color + action rows.
/// Reused for both removing an annotated highlight (`.highlight`) and deleting
/// only a highlight's note (`.note`).
struct HighlightPopoverDeleteConfirm: View {
    enum Kind: Equatable, Sendable {
        case highlight
        case note
    }

    let theme: ReaderThemeV2
    var kind: Kind = .highlight
    let onAction: (HighlightPopoverAction) -> Void

    private var dangerColor: Color {
        Color(theme.isDark
            ? UIColor(red: 0.91, green: 0.56, blue: 0.56, alpha: 1)
            : UIColor(red: 0.66, green: 0.23, blue: 0.23, alpha: 1))
    }

    private var titleText: String {
        switch kind {
        case .highlight: return "Remove this highlight?"
        case .note:      return "Delete this note?"
        }
    }

    private var bodyText: String {
        switch kind {
        case .highlight: return "The highlight and its note will be removed. Can't be undone."
        case .note:      return "The highlight stays on the page. Can't be undone."
        }
    }

    private var confirmLabel: String {
        switch kind {
        case .highlight: return "Remove"
        case .note:      return "Delete note"
        }
    }

    private var confirmAction: HighlightPopoverAction {
        switch kind {
        case .highlight: return .confirmDelete
        case .note:      return .confirmDeleteNote
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(titleText)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Color(theme.inkColor))
                .padding(.bottom, 4)
            Text(bodyText)
                .font(.system(size: 11.5))
                .foregroundColor(Color(theme.subColor))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 10)
            HStack(spacing: 8) {
                Button {
                    onAction(.cancelEdit)
                } label: {
                    Text("Cancel")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Color(theme.inkColor))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color(theme.ruleColor), lineWidth: 0.5)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("highlightPopoverCancelDelete")
                Button {
                    onAction(confirmAction)
                } label: {
                    Text(confirmLabel)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 8).fill(dangerColor))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("highlightPopoverConfirmDelete")
            }
        }
        .padding(EdgeInsets(top: 12, leading: 14, bottom: 14, trailing: 14))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color(theme.ruleColor))
                .frame(height: 0.5)
        }
    }
}
#endif
