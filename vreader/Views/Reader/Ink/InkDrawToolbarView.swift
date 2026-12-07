// Purpose: Compact floating draw toolbar shown while ink draw mode is active
// (task 0023 §1 & §3): 6 highlight color swatches, Undo, Eraser toggle, a
// top/bottom move button (task 0042: the toolbar floats over the page), and Done.
//
// @coordinates-with: InkModels.swift, InkDrawingSession.swift,
//   InkOverlayView.swift, ReadiumEPUBHost+Ink.swift

import SwiftUI

/// Compact floating pill toolbar for translucent highlighter ink drawing.
struct InkDrawToolbarView: View {
    /// UserDefaults key remembering which screen edge the toolbar sits on.
    nonisolated static let atTopDefaultsKey = "inkDrawToolbarAtTop"

    let theme: ReaderThemeV2
    let selectedColor: InkHighlightColor
    let tool: InkTool
    let canUndo: Bool
    let isAtTop: Bool
    var unanchoredCount: Int = 0
    var onShowUnanchored: (() -> Void)? = nil
    let onSelectColor: (InkHighlightColor) -> Void
    let onUndo: () -> Void
    let onToggleEraser: () -> Void
    let onTogglePosition: () -> Void
    let onDone: () -> Void

    nonisolated static func unanchoredBannerLabel(count: Int) -> String? {
        guard count > 0 else { return nil }
        return count == 1
            ? "1 drawing on missing page"
            : "\(count) drawings on missing pages"
    }

    var body: some View {
        VStack(spacing: 8) {
            if let bannerLabel = Self.unanchoredBannerLabel(count: unanchoredCount),
               let onShowUnanchored {
                unanchoredBannerButton(label: bannerLabel, action: onShowUnanchored)
            }
            mainToolbarPill
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("inkDrawToolbar")
    }

    private func unanchoredBannerButton(label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 12, weight: .semibold))
                Text(label)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(Color(theme.inkColor))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(toolbarBackground)
            .clipShape(Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(Color(theme.ruleColor), lineWidth: 0.75)
            }
            .shadow(color: Color.black.opacity(theme.isDark ? 0.45 : 0.12), radius: 6, y: 2)
        }
        .accessibilityLabel(label)
        .accessibilityHint("View and manage drawings whose page is missing from this book")
        .accessibilityIdentifier("inkUnanchoredButton")
    }

    private var mainToolbarPill: some View {
        HStack(spacing: 6) {
            colorSwatches
            divider
            undoButton
            eraserButton
            positionButton
            divider
            doneButton
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(toolbarBackground)
        .clipShape(Capsule())
        .overlay {
            Capsule()
                .strokeBorder(Color(theme.ruleColor), lineWidth: 0.75)
        }
        .shadow(color: Color.black.opacity(theme.isDark ? 0.45 : 0.14), radius: 10, y: 4)
    }

    private var toolbarBackground: Color {
        theme.usesBackgroundImage
            ? Color.black.opacity(0.75)
            : Color(theme.chromeColor)
    }

    private var colorSwatches: some View {
        HStack(spacing: 4) {
            ForEach(InkHighlightColor.allCases, id: \.self) { color in
                let isSelected = (tool == .highlighter && selectedColor == color)
                Button {
                    onSelectColor(color)
                } label: {
                    Circle()
                        .fill(InkHighlightColor.swiftUIColor(for: color.rawValue))
                        .frame(width: 22, height: 22)
                        .overlay {
                            Circle()
                                .strokeBorder(
                                    isSelected ? Color(theme.inkColor) : Color(theme.ruleColor),
                                    lineWidth: isSelected ? 2.2 : 0.75
                                )
                        }
                        .padding(2)
                }
                .accessibilityLabel("\(color.accessibilityName) highlighter")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier("inkColorSwatch_\(color.rawValue)")
            }
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(Color(theme.ruleColor))
            .frame(width: 1, height: 20)
    }

    private var undoButton: some View {
        Button(action: onUndo) {
            Image(systemName: "arrow.uturn.backward")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(canUndo ? Color(theme.inkColor) : Color(theme.subColor).opacity(0.45))
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .disabled(!canUndo)
        .accessibilityLabel("Undo last stroke")
        .accessibilityIdentifier("inkUndoButton")
    }

    private var eraserButton: some View {
        let active = (tool == .eraser)
        return Button(action: onToggleEraser) {
            Image(systemName: active ? "eraser.fill" : "eraser")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(active ? Color(theme.accentColor) : Color(theme.inkColor))
                .frame(width: 30, height: 30)
                .background {
                    if active {
                        Circle().fill(Color(theme.accentColor).opacity(0.16))
                    }
                }
                .contentShape(Rectangle())
        }
        .accessibilityLabel(active ? "Disable eraser" : "Enable eraser")
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("inkEraserButton")
    }

    private var positionButton: some View {
        Button(action: onTogglePosition) {
            Image(systemName: isAtTop ? "arrow.down.to.line" : "arrow.up.to.line")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color(theme.inkColor))
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(isAtTop ? "Move toolbar to bottom" : "Move toolbar to top")
        .accessibilityIdentifier("inkToolbarPositionButton")
    }

    private var doneButton: some View {
        Button(action: onDone) {
            Text("Done")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color(theme.accentColor))
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Done drawing")
        .accessibilityIdentifier("inkDoneButton")
    }
}

/// Accessible fallback sheet listing caller-owned ink annotations whose anchor
/// `href` is absent from the current rendition (§6, finding #10), allowing the
/// user to inspect and delete them without discarding them automatically.
struct InkUnanchoredListSheet: View {
    let records: [InkAnnotationRecord]
    let onDelete: (UUID) -> Void
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            Group {
                if records.isEmpty {
                    ContentUnavailableView(
                        "No Missing-Page Drawings",
                        systemImage: "checkmark.circle",
                        description: Text("All drawings belong to pages in this book.")
                    )
                } else {
                    List {
                        Section {
                            ForEach(records) { record in
                                unanchoredRow(record)
                            }
                        } footer: {
                            Text("These drawings belong to chapters not present in this edition of the book.")
                        }
                    }
                }
            }
            .navigationTitle("Missing-Page Drawings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDismiss)
                        .accessibilityIdentifier("inkUnanchoredSheetDoneButton")
                }
            }
        }
        .accessibilityIdentifier("inkUnanchoredSheet")
    }

    private func unanchoredRow(_ record: InkAnnotationRecord) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(InkHighlightColor.swiftUIColor(for: record.color))
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(record.locator.href)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                let strokeCount = record.strokes.count
                Text(strokeCount == 1 ? "1 stroke" : "\(strokeCount) strokes")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let snippet = record.locator.text?.after, !snippet.isEmpty {
                    Text(snippet)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer()

            Button(role: .destructive) {
                onDelete(record.id)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Delete drawing from \(record.locator.href)")
            .accessibilityIdentifier("inkUnanchoredDelete_\(record.id.uuidString)")
        }
    }
}
