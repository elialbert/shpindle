// Purpose: Task 0227 — the sheet for a tapped highlight that teammates share: the
// root (a teammate's or yours), the replies in created order with who wrote them,
// and a Reply field. Replaces the read-only teammate card (task 0099) as what a tap
// on a teammate's highlight, or on a reply badge, opens. Your replies can be edited
// or deleted here; teammates' rows are read-only.
//
// @coordinates-with: AnnotationThreadModel.swift, AnnotationThreads.swift,
//   TeammateAnnotationTap.swift, TeammateAnnotationCard.swift

import SwiftUI

struct AnnotationThreadView: View {
    let thread: AnnotationThread
    @Bindable var model: AnnotationThreadModel
    /// Saves the draft; true when it was saved.
    let onSend: @MainActor () async -> Bool
    let onDelete: (UUID) -> Void
    /// Task 0248: what the Updates conversation puts above the thread (book, chapter, page).
    var header: AnyView? = nil
    /// Task 0248: the sentence or two around the quote, de-emphasised either side of it.
    var context: AnnotationQuoteContext? = nil
    /// Task 0248: each entry says when it was written (the Updates conversation).
    var showsTimes = false
    @FocusState private var fieldFocused: Bool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let header { header }
                    if let head = thread.head { headCard(head) }
                    ForEach(thread.tail) { item in
                        Divider().padding(.leading, 16)
                        replyRow(item).id(item.id)
                    }
                }
                .padding(.bottom, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: thread.tail.last?.id) { _, last in
                guard let last else { return }
                withAnimation { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { inputBar }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("annotationThread")
    }

    // MARK: - Rows

    private func headCard(_ item: AnnotationThreadItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TeammateChip(text: item.author.initial, colorSlot: item.author.colorSlot, size: 22)
                    .accessibilityHidden(true)
                Text("\(item.author.possessive) highlight").font(.subheadline.weight(.semibold)).lineLimit(1)
                    .accessibilityIdentifier("teammateAnnotationTitle")
                Spacer(minLength: 0)
                if showsTimes, let time = item.createdAt { timeText(time) }
            }
            quoteText(item.quote)
                .accessibilityLabel(quoteAccessibilityLabel(item.quote))
                .accessibilityIdentifier("teammateAnnotationQuote")
            if thread.root == nil {
                Text("The highlight this answers is no longer shared.")
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("annotationThreadRootMissing")
            }
            if let note = item.note {
                Text(note).font(.callout).foregroundStyle(.secondary)
                    .accessibilityLabel("\(item.author.isMe ? "Your" : item.author.label + "'s") note: \(note)")
                    .accessibilityIdentifier("teammateAnnotationNote")
            }
            if item.isMine, case .own(let id) = item.source, thread.root == nil {
                ownActions(id)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("teammateAnnotationCard")
    }

    private func replyRow(_ item: AnnotationThreadItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            TeammateChip(text: item.author.initial, colorSlot: item.author.colorSlot, size: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(item.author.label).font(.footnote.weight(.semibold)).lineLimit(1)
                    if showsTimes, let time = item.createdAt { timeText(time) }
                }
                Text(item.note ?? "").font(.callout).multilineTextAlignment(.leading)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Reply from \(item.author.label): \(item.note ?? "")" + spokenTime(item.createdAt))
            Spacer(minLength: 0)
            if case .own(let id) = item.source { ownActions(id) }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(model.editing.map { .own($0) } == item.source ? Color.accentColor.opacity(0.08) : .clear)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("annotationThreadReply-\(item.id)")
    }

    /// The quote, with its surrounding sentences in secondary colour when known.
    private func quoteText(_ quote: String) -> Text {
        guard let context else { return Text(quote).font(.body) }
        var text = Text("")
        if let before = context.before { text = text + Text(before + " ").foregroundStyle(.secondary) }
        text = text + Text(quote).foregroundStyle(.primary)
        if let after = context.after { text = text + Text(" " + after).foregroundStyle(.secondary) }
        return text.font(.body)
    }

    private func quoteAccessibilityLabel(_ quote: String) -> String {
        guard let context else { return "Highlighted text: \(quote)" }
        let around = [context.before, quote, context.after].compactMap { $0 }.joined(separator: " ")
        return "Highlighted text: \(quote). In context: \(around)"
    }

    private func timeText(_ date: Date) -> some View {
        // Read in place on the head card; a reply row speaks it in its own label.
        Text(Self.timeLabel(date)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }

    private func spokenTime(_ date: Date?) -> String {
        guard showsTimes, let date else { return "" }
        return ", \(Self.timeLabel(date))"
    }

    /// "Today 9:41", "Yesterday 18:02", else "12 Dec, 9:41".
    static func timeLabel(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return "Today \(time)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday \(time)"
        }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private func ownActions(_ id: UUID) -> some View {
        Menu {
            Button {
                model.beginEditing(id)
                fieldFocused = true
            } label: { Label("Edit Reply", systemImage: "pencil") }
            Button(role: .destructive) { onDelete(id) } label: { Label("Delete Reply", systemImage: "trash") }
        } label: {
            Image(systemName: "ellipsis.circle").font(.body).foregroundStyle(.secondary)
                .frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .accessibilityLabel("Your reply options")
        .accessibilityIdentifier("annotationThreadReplyMenu")
    }

    // MARK: - Reply field

    private var replyPrompt: String {
        guard let head = thread.root ?? thread.head else { return "Reply" }
        return head.author.isMe ? "Reply" : "Reply to \(head.author.name ?? "teammate")"
    }

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let error = model.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red)
                    .accessibilityIdentifier("annotationThreadError")
            }
            if model.editing != nil {
                HStack {
                    Text("Editing your reply").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { model.cancelEditing() }.font(.caption)
                        .accessibilityIdentifier("annotationThreadCancelEdit")
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField(replyPrompt, text: $model.draft, axis: .vertical)
                    .lineLimit(1...5)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 18).fill(Color.primary.opacity(0.06)))
                    .focused($fieldFocused)
                    .onChange(of: fieldFocused) { _, focused in
                        NoteKeyboardTelemetry.noteFocus(focused, editor: "threadReply")
                    }
                    .accessibilityLabel(model.editing == nil ? replyPrompt : "Edit your reply")
                    .accessibilityIdentifier("annotationThreadReplyField")
                Button {
                    // Saved: the keyboard goes, so the whole thread (and your reply) shows.
                    Task { if await onSend() { fieldFocused = false } }
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 30))
                        .symbolRenderingMode(.hierarchical)
                }
                .disabled(!model.canSend)
                .accessibilityLabel(model.editing == nil ? "Send reply" : "Save reply")
                .accessibilityIdentifier("annotationThreadSend")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.bar)
    }
}

/// Opens the thread sheet on `.teammateAnnotationTapped` (a teammate's highlight,
/// or a reply badge). Your highlights are loaded from the store; teammates' are
/// read live, so a poll that lands while the sheet is open shows at once.
struct AnnotationThreadPresenter: ViewModifier {
    let controller: TeamPresenceController
    let bookKey: String
    var isLowLight = false
    /// PDF: the drawn rects of a teammate's highlight, so a reply anchors on them.
    var pdfAnchor: @MainActor (String) -> AnnotationAnchor? = { _ in nil }
    @Environment(\.persistenceActor) private var store
    /// Turning "Show teammate presence" off closes the sheet: it holds teammates' names and notes.
    @AppStorage(TeamPresenceController.enabledKey) private var presenceEnabled = true
    /// Holds the one model across taps. A reference, so the tap handler and the
    /// sheet's dismiss read the live model, never a copy of this view from an
    /// earlier body (a sheet closure reading an optional `@State` saw nil).
    @State private var holder = AnnotationThreadHolder()
    /// The model the sheet shows, handed to the sheet as its item.
    @State private var shown: AnnotationThreadModel?

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .teammateAnnotationTapped)) { note in
                guard let event = note.object as? TeammateAnnotationTapEvent, presenceEnabled else { return }
                open(AnnotationThreadSource(tapId: event.annotationId))
            }
            .onChange(of: presenceEnabled) { _, enabled in
                if !enabled { shown = nil }
            }
            .sheet(item: $shown, onDismiss: { [holder] in
                holder.isShowing = false
                holder.model?.close()
            }) { model in
                sheetContent(model)
                    // Your highlights changed (a reply saved here or by sync): re-read them.
                    .onReceive(NotificationCenter.default.publisher(for: .readerAnnotationsDidChange)) { _ in
                        Task { await model.reload() }
                    }
                    .lowLightDimmed(.overlay, isActive: isLowLight)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
    }

    private func open(_ source: AnnotationThreadSource) {
        let model = holder.model ?? AnnotationThreadModel(store: store, bookKey: bookKey)
        holder.model = model
        // One tap can arrive twice (a decoration and its badge, or two observers):
        // the thread already opening or open for it stays as it is.
        if model.source == source, holder.isShowing || !model.isLoaded { return }
        Task {
            // A newer tap or a close came first: this one is stale.
            guard await model.open(source) else { return }
            // A tap on something that is gone by now (stale decoration) shows nothing.
            if model.thread(teammates: controller.annotationDisplays(), me: controller.me) != nil {
                holder.isShowing = true
                shown = model
            } else {
                model.close()
            }
        }
    }

    @ViewBuilder
    private func sheetContent(_ model: AnnotationThreadModel) -> some View {
        if let thread = model.thread(teammates: controller.annotationDisplays(), me: controller.me) {
            AnnotationThreadView(
                thread: thread, model: model,
                onSend: {
                    let teammates = controller.annotationDisplays()
                    let me = controller.me
                    return await model.send(teammates: teammates, me: me, pdfAnchor: pdfAnchor)
                },
                onDelete: { id in Task { await model.delete(id) } })
        } else {
            Text("This highlight is no longer shared.")
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("annotationThreadGone")
        }
    }
}

/// The thread presenter's model and whether its sheet is up, kept in one
/// reference across body updates.
@MainActor
final class AnnotationThreadHolder {
    var model: AnnotationThreadModel?
    var isShowing = false
}

extension View {
    func annotationThreadPresenter(
        controller: TeamPresenceController, bookKey: String, isLowLight: Bool = false,
        pdfAnchor: @escaping @MainActor (String) -> AnnotationAnchor? = { _ in nil }
    ) -> some View {
        modifier(AnnotationThreadPresenter(
            controller: controller, bookKey: bookKey, isLowLight: isLowLight, pdfAnchor: pdfAnchor))
    }
}
