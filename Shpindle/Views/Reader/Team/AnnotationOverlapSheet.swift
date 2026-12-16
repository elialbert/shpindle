// Purpose: Task 0164 — the popover for a tap on text covered by more than one
// annotation. Lists every one (yours first, then teammates by position) with who
// made it, the highlighted text and the note. A row opens that annotation's usual
// detail: yours in the editable highlight popover, a teammate's in its thread
// sheet (task 0227).
//
// @coordinates-with: AnnotationOverlap.swift, TeammateAnnotationTap.swift,
//   TeammateAnnotationCard.swift, HighlightPopoverModifier.swift

import SwiftUI

struct AnnotationOverlapList: View {
    let entries: [AnnotationOverlapEntry]
    let onSelect: (AnnotationOverlapEntry) -> Void

    var body: some View {
        ScrollView {
            // Lazy, so a spot with very many annotations still lists them all without laying out every row at once.
            LazyVStack(alignment: .leading, spacing: 0) {
                Text("\(entries.count) annotations here")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 8)
                    .accessibilityIdentifier("annotationOverlapTitle")
                ForEach(entries) { entry in
                    Button { onSelect(entry) } label: { row(entry) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("annotationOverlapRow-\(entry.id)")
                    Divider().padding(.leading, 16)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("annotationOverlapList")
    }

    @ViewBuilder
    private func row(_ entry: AnnotationOverlapEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let initial = entry.initial, let slot = entry.colorSlot {
                    TeammateChip(text: initial, colorSlot: slot, size: 20)
                }
                Text(entry.authorLabel).font(.footnote.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            Text(entry.quote).font(.callout).lineLimit(3).multilineTextAlignment(.leading)
            if let note = entry.note {
                Text(note).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// Shows the overlap list on `.annotationOverlapTapped`. A row closes the sheet and
/// then opens that annotation's detail: your highlight popover, or a teammate's
/// thread sheet (task 0227).
struct AnnotationOverlapPresenter: ViewModifier {
    let controller: TeamPresenceController
    var isLowLight = false
    /// Turning "Show teammate presence" off closes the sheet: it holds teammates' names and notes.
    @AppStorage(TeamPresenceController.enabledKey) private var presenceEnabled = true
    @State private var event: AnnotationOverlapEvent?
    /// Run once the sheet has finished closing.
    @State private var afterDismiss: (@MainActor () -> Void)?

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .annotationOverlapTapped)) { note in
                guard let tapped = note.object as? AnnotationOverlapEvent else { return }
                event = tapped
            }
            .onChange(of: presenceEnabled) { _, enabled in
                guard !enabled else { return }
                afterDismiss = nil
                event = nil
            }
            .sheet(item: Binding(
                get: { event.map { Item(event: $0) } },
                set: { if $0 == nil { event = nil } }
            ), onDismiss: {
                let action = afterDismiss
                afterDismiss = nil
                action?()
            }) { item in
                AnnotationOverlapList(entries: item.event.entries) { select($0, in: item.event) }
                    .lowLightDimmed(.overlay, isActive: isLowLight)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
    }

    private func select(_ entry: AnnotationOverlapEntry, in event: AnnotationOverlapEvent) {
        switch entry.source {
        case .teammate(let id):
            // Task 0227: a teammate's highlight opens its thread (with the Reply field).
            guard controller.annotationDisplays().contains(where: { $0.id == id }) else { return }
            let rect = event.sourceRect
            afterDismiss = {
                NotificationCenter.default.post(
                    name: .teammateAnnotationTapped,
                    object: TeammateAnnotationTapEvent(annotationId: id, sourceRect: rect))
            }
            self.event = nil
        case .own(let id):
            let rect = event.sourceRect
            afterDismiss = {
                NotificationCenter.default.post(
                    name: .readerHighlightTapped,
                    object: ReaderHighlightTapEvent(highlightID: id, sourceRect: rect))
            }
            self.event = nil
        }
    }

    private struct Item: Identifiable {
        let event: AnnotationOverlapEvent
        var id: String { event.entries.map(\.id).joined(separator: "|") }
    }
}

extension View {
    func annotationOverlapPresenter(controller: TeamPresenceController, isLowLight: Bool = false) -> some View {
        modifier(AnnotationOverlapPresenter(controller: controller, isLowLight: isLowLight))
    }
}
