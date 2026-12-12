// Purpose: The read-only card shown when a teammate's highlight or note is tapped
// (task 0099): the quote, the note and who made it. No edit, delete or recolour.
//
// @coordinates-with: TeammateAnnotationTap.swift, TeamPresenceController.swift

import SwiftUI

/// Everything the card shows, derived from a display item. Pure for tests.
struct TeammateAnnotationCardContent: Equatable {
    let initial: String
    let colorSlot: Int
    let authorLabel: String
    /// "Sam's highlight" when the teammate's name is known, else "Teammate's highlight"
    /// (task 0105); "note" for a note.
    let title: String
    let quote: String
    let note: String?

    init(_ item: TeammateAnnotationDisplay) {
        initial = item.member.initial
        colorSlot = item.member.colorSlot
        let name = item.member.username
        authorLabel = name ?? "\(item.member.initial) (teammate)"
        let what = item.annotation.kind == .note ? "note" : "highlight"
        title = "\(name ?? "Teammate")'s \(what)"
        quote = item.annotation.quote
        note = item.annotation.note
    }
}

struct TeammateAnnotationCard: View {
    let content: TeammateAnnotationCardContent

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TeammateChip(text: content.initial, colorSlot: content.colorSlot, size: 22)
                Text(content.title).font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .accessibilityIdentifier("teammateAnnotationTitle")
                Spacer(minLength: 0)
            }
            Text(content.quote)
                .font(.body)
                .accessibilityIdentifier("teammateAnnotationQuote")
            if let note = content.note {
                Divider()
                Text(note).font(.callout).foregroundStyle(.secondary)
                    .accessibilityIdentifier("teammateAnnotationNote")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("teammateAnnotationCard")
    }
}

/// Presents the card when a teammate annotation is tapped. Looks the annotation up
/// in the controller's current (setting-filtered) set, so a stale tap shows nothing.
struct TeammateAnnotationCardPresenter: ViewModifier {
    let controller: TeamPresenceController
    /// Task 0157: the reader theme's `supportsLowLight`.
    var isLowLight = false
    @State private var shown: TeammateAnnotationCardContent?

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .teammateAnnotationTapped)) { note in
                guard let event = note.object as? TeammateAnnotationTapEvent,
                      let item = controller.annotationDisplays().first(where: { $0.id == event.annotationId })
                else { return }
                shown = TeammateAnnotationCardContent(item)
            }
            .sheet(item: Binding(
                get: { shown.map(CardItem.init) },
                set: { if $0 == nil { shown = nil } }
            )) { item in
                TeammateAnnotationCard(content: item.content)
                    .lowLightDimmed(.overlay, isActive: isLowLight)
                    .presentationDetents([.height(220), .medium])
                    .presentationDragIndicator(.visible)
            }
    }

    private struct CardItem: Identifiable {
        let content: TeammateAnnotationCardContent
        var id: String { content.quote + content.initial }
    }
}

extension View {
    func teammateAnnotationCardPresenter(
        controller: TeamPresenceController, isLowLight: Bool = false
    ) -> some View {
        modifier(TeammateAnnotationCardPresenter(controller: controller, isLowLight: isLowLight))
    }
}
