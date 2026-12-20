// Purpose: Feature #64 WI-4 / Task 0014 — `HighlightActionCardView`, the
// SwiftUI unified highlight-action popover (`.card` and `.sheet` shells; shared
// subviews in `HighlightActionCardSubviews.swift`). Shows Edit + Delete note
// for annotated highlights, and `HighlightNoteDraftEditor` keeps local `@State`
// keyed by `.id(content.id)` so typing never drops keystrokes while still
// resetting cleanly on a highlight swap and mirroring changes to `onDraftChange`.
//
// @coordinates-with: HighlightActionCardSubviews.swift,
//   HighlightPopoverDeleteConfirm.swift, HighlightPopoverContent.swift,
//   HighlightPopoverMode.swift, HighlightPopoverAction.swift,
//   HighlightPopoverModifierBody.swift, ReaderThemeV2.swift

#if canImport(UIKit)
import SwiftUI
import UIKit

/// The unified highlight-action popover view.
struct HighlightActionCardView: View {
    let content: HighlightPopoverContent
    let theme: ReaderThemeV2
    /// The card's interaction sub-state.
    let mode: HighlightPopoverMode
    /// `.card` (anchored, with notch) or `.sheet` (bottom) outer shell.
    let form: HighlightPopoverForm
    /// Presenter-owned note-editor draft (R1-6 — a controlled component).
    let noteDraft: String
    /// Transient press feedback on a color circle.
    let pressedColor: NamedHighlightColor?
    let onAction: (HighlightPopoverAction) -> Void
    let onDraftChange: (String) -> Void
    let onDismiss: () -> Void
    /// Task 0233: tallest the anchored card may be (the presenter passes the screen height
    /// minus margins); taller content scrolls.
    var maxCardHeight: CGFloat = 640

    var body: some View {
        // Task 0157: the card is presented by UIKit (popover / sheet), outside
        // the reader's dimmed hierarchy, so it dims itself by the same rule.
        Group {
            switch form {
            case .card:
                cardShell
            case .sheet:
                sheetShell
            }
        }
        .lowLightDimmed(form == .sheet ? .overlay : .multiply, isActive: theme.supportsLowLight)
    }

    // MARK: - Outer shells

    private var cardShell: some View {
        // Task 0233: at accessibility text sizes the content outgrows the popover's
        // height; it then scrolls instead of being clipped. When it fits, nothing changes.
        // Task 0240: never while a note is edited. The keyboard shrinks the popover, the
        // fit check then swapped in the ScrollView copy, which rebuilt the note field and
        // dropped its focus; the keyboard left, the card grew back, the field refocused, and
        // round again (the card bounced and the keyboard never stayed). The presenter moves
        // an editing card to where it fits instead.
        Group {
            if mode == .editing {
                cardContent
            } else {
                ViewThatFits(in: .vertical) {
                    cardContent
                    ScrollView { cardContent }
                        .scrollBounceBehavior(.basedOnSize)
                }
            }
        }
            .frame(maxHeight: maxCardHeight)
            .frame(width: 320)
            .background(
                RoundedRectangle(cornerRadius: 16)
                    .fill(surfaceColor)
                    .shadow(color: .black.opacity(0.28), radius: 20, x: 0, y: 14)
            )
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("highlightPopoverCard")
    }

    private var sheetShell: some View {
        VStack(spacing: 0) {
            // Drag handle.
            RoundedRectangle(cornerRadius: 3)
                .fill(Color(theme.isDark
                    ? UIColor.white.withAlphaComponent(0.18)
                    : UIColor.black.withAlphaComponent(0.12)))
                .frame(width: 36, height: 5)
                .padding(.top, 6)
            cardContent
        }
        .background(
            RoundedRectangle(cornerRadius: 18)
                .fill(surfaceColor)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("highlightPopoverSheet")
    }

    // MARK: - Shared content

    @ViewBuilder
    private var cardContent: some View {
        VStack(spacing: 0) {
            HighlightPopoverMetaRow(content: content, theme: theme, onDismiss: onDismiss)
            HighlightPopoverExcerpt(content: content, theme: theme)

            if mode == .confirmingDelete {
                HighlightPopoverDeleteConfirm(theme: theme, kind: .highlight, onAction: onAction)
            } else if mode == .confirmingDeleteNote {
                HighlightPopoverDeleteConfirm(theme: theme, kind: .note, onAction: onAction)
            } else {
                noteRegion
                if mode != .editing {
                    HighlightPopoverColorRow(
                        content: content, theme: theme,
                        pressedColor: pressedColor, onAction: onAction
                    )
                    HighlightPopoverActionRow(theme: theme, onAction: onAction)
                }
            }
        }
    }

    // MARK: - Note region (reading / empty / editing)

    @ViewBuilder
    private var noteRegion: some View {
        switch mode {
        case .editing:
            editingNote
        case .reading, .confirmingDelete, .confirmingDeleteNote:
            if content.isEmpty {
                emptyNote
            } else {
                readingNote
            }
        }
    }

    private var editingNote: some View {
        HighlightNoteDraftEditor(
            initialDraft: noteDraft,
            theme: theme,
            fillsHeight: form == .sheet,
            onDraftChange: onDraftChange,
            onCancel: { onAction(.cancelEdit) },
            onSave: { onAction(.saveNote($0)) }
        )
        .id(content.id)
    }

    private var emptyNote: some View {
        Button {
            onAction(.beginEdit)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .medium))
                Text("Add a note…")
                    .font(Font(ReaderTypography.body(for: .sourceSerif4, size: 13)))
                    .italic()
            }
            .foregroundColor(Color(theme.subColor))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(style: StrokeStyle(lineWidth: 1, dash: [3]))
                    .foregroundColor(Color(theme.ruleColor))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(EdgeInsets(top: 0, leading: 12, bottom: 10, trailing: 12))
        .accessibilityIdentifier("highlightPopoverAddNote")
    }

    private var readingNote: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                onAction(.beginEdit)
            } label: {
                Text(content.note ?? "")
                    .font(Font(ReaderTypography.body(for: .sourceSerif4, size: 14)))
                    .foregroundColor(Color(theme.inkColor))
                    .lineLimit(6)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("highlightPopoverReadingNote")

            HStack(spacing: 12) {
                Button {
                    onAction(.beginEdit)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "pencil")
                            .font(.system(size: 11))
                        Text("Edit")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundColor(Color(theme.subColor))
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("highlightPopoverEditNote")

                Spacer(minLength: 0)

                Button {
                    onAction(.requestDeleteNote)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "trash")
                            .font(.system(size: 11))
                        Text("Delete note")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundColor(NotesDeleteInk.danger(theme))
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("highlightPopoverDeleteNote")
            }
        }
        .padding(EdgeInsets(top: 8, leading: 12, bottom: 10, trailing: 12))
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(theme.isDark
                    ? UIColor.white.withAlphaComponent(0.035)
                    : UIColor.black.withAlphaComponent(0.025)))
        )
        .padding(EdgeInsets(top: 0, leading: 12, bottom: 10, trailing: 12))
    }

    // MARK: - Colors

    private var surfaceColor: Color {
        Color(theme.isDark
            ? UIColor(red: 0.165, green: 0.153, blue: 0.141, alpha: 1)   // #2a2724
            : UIColor(red: 0.988, green: 0.973, blue: 0.941, alpha: 1))  // #fcf8f0
    }
}

/// The inline note-editor section (`TextEditor` + Cancel/Save). Keeps local
/// `@State` while typing so the UIKit-hosted card never reassigns `rootView`
/// mid-keystroke (which dropped characters in `TextEditor`), while mirroring
/// every change up to `onDraftChange` and resetting via `.id(content.id)` on a
/// highlight swap (R1-6).
struct HighlightNoteDraftEditor: View {
    let theme: ReaderThemeV2
    /// Task 0241: in the bottom sheet the box takes all the height down to the keyboard.
    let fillsHeight: Bool
    let onDraftChange: (String) -> Void
    let onCancel: () -> Void
    let onSave: (String) -> Void
    @State private var draftText: String
    @FocusState private var noteFocused: Bool

    init(
        initialDraft: String,
        theme: ReaderThemeV2,
        fillsHeight: Bool = false,
        onDraftChange: @escaping (String) -> Void,
        onCancel: @escaping () -> Void,
        onSave: @escaping (String) -> Void
    ) {
        self.theme = theme
        self.fillsHeight = fillsHeight
        self.onDraftChange = onDraftChange
        self.onCancel = onCancel
        self.onSave = onSave
        _draftText = State(initialValue: initialDraft)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextEditor(text: $draftText)
                .font(Font(ReaderTypography.body(for: .sourceSerif4, size: 14)))
                .foregroundColor(Color(theme.inkColor))
                .scrollContentBackground(.hidden)
                .frame(minHeight: 84, maxHeight: fillsHeight ? .infinity : 132)
                .padding(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color(theme.isDark
                            ? UIColor.white.withAlphaComponent(0.05)
                            : UIColor.black.withAlphaComponent(0.035)))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color(theme.accentColor).opacity(0.27), lineWidth: 1)
                )
                .autoFocusNoteField($noteFocused, editor: "card")
                .accessibilityIdentifier("highlightPopoverNoteEditor")
                .onChange(of: draftText) { _, newValue in
                    onDraftChange(newValue)
                }
            HStack(spacing: 4) {
                Spacer(minLength: 0)
                Button(action: onCancel) {
                    Text("Cancel")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Color(theme.subColor))
                        .padding(.vertical, 6)
                        .padding(.horizontal, 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("highlightPopoverEditCancel")
                Button {
                    onSave(draftText)
                } label: {
                    Text("Save")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 14)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color(theme.accentColor)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("highlightPopoverEditSave")
            }
            .padding(.top, 6)
        }
        .padding(EdgeInsets(top: 0, leading: 12, bottom: 10, trailing: 12))
    }
}
#endif
