// Purpose: Compact floating draw toolbar shown while ink draw mode is active
// (task 0023 §1 & §3): 6 highlight color swatches, Undo, Eraser toggle, and Done.
// Keeps the reading page unobstructed while drawing.
//
// @coordinates-with: InkModels.swift, InkDrawingSession.swift,
//   InkOverlayView.swift, ReadiumEPUBHost+Ink.swift

import SwiftUI

/// Compact floating pill toolbar for translucent highlighter ink drawing.
struct InkDrawToolbarView: View {
    let theme: ReaderThemeV2
    let selectedColor: InkHighlightColor
    let tool: InkTool
    let canUndo: Bool
    let onSelectColor: (InkHighlightColor) -> Void
    let onUndo: () -> Void
    let onToggleEraser: () -> Void
    let onDone: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            colorSwatches
            divider
            undoButton
            eraserButton
            divider
            doneButton
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(toolbarBackground)
        .clipShape(Capsule())
        .overlay {
            Capsule()
                .strokeBorder(Color(theme.ruleColor), lineWidth: 0.75)
        }
        .shadow(color: Color.black.opacity(theme.isDark ? 0.45 : 0.14), radius: 10, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("inkDrawToolbar")
    }

    private var toolbarBackground: Color {
        theme.usesBackgroundImage
            ? Color.black.opacity(0.75)
            : Color(theme.chromeColor)
    }

    private var colorSwatches: some View {
        HStack(spacing: 8) {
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
