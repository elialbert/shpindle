// Purpose: Task 0164 — a teammate's highlight or note as a row in the Highlights
// list. Read-only: who it is from, the passage, the note. Tapping jumps to it.
// No ⋯ menu, no delete, no swipe drawer.
//
// @coordinates-with: HighlightsSheet.swift, MergedAnnotationList.swift,
//   TeammateAnnotationCard.swift

import SwiftUI

struct TeammateListCard: View {
    let theme: ReaderThemeV2
    let display: TeammateAnnotationDisplay
    let metaLabel: String
    let onJump: () -> Void

    var body: some View {
        let content = TeammateAnnotationCardContent(display)
        Button(action: onJump) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TeammateChip(text: content.initial, colorSlot: content.colorSlot, size: 22)
                    Text(content.authorLabel)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                        .accessibilityIdentifier("teammateListAuthor")
                    if !metaLabel.isEmpty {
                        Text(metaLabel).font(.system(size: 11.5)).opacity(0.6).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                Text(content.quote)
                    .font(.system(size: 14.5))
                    .multilineTextAlignment(.leading)
                    .lineLimit(6)
                if let note = content.note, !note.isEmpty {
                    Text(note)
                        .font(.system(size: 13))
                        .opacity(0.75)
                        .multilineTextAlignment(.leading)
                        .accessibilityIdentifier("teammateListNote")
                }
            }
            .foregroundStyle(Color(theme.inkColor))
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(theme.isDark ? 0.07 : 0.045)))
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("teammateListCard-\(display.annotation.id)")
    }
}
