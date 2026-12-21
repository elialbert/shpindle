// Purpose: Task 0248 — the conversation a tap on a teammate note in Updates pushes: book,
// chapter and page on top, then the quote in its surrounding sentences, the whole thread
// (root and every reply, with who and when) and a Reply field, all without opening the book.
// "Show in Book" takes the 0245 deep link.
//
// Key decisions:
// - The thread is `AnnotationThreadModel` + `AnnotationThreadView`, the reader's own: a reply
//   is saved and synced exactly as one written in the reader (task 0227).
// - Teammates' notes come from the caches (the reader's last-known set and the update pull's
//   notes), so it works offline; the reply is queued like any highlight.
// - The page label is filled in when ready: cached map at once, else a background build. The
//   chapter shows meanwhile; nothing spins. Late results are dropped once the view is gone.
//
// @coordinates-with: UpdateCenterView.swift, UpdateCenterTeamNotes.swift, UpdateConversation.swift,
//   AnnotationPageIndex.swift, AnnotationThreadSheet.swift, AnnotationThreadModel.swift

import Combine
import SwiftUI

/// What a tap on a note in an expanded Updates row pushes.
struct UpdateConversationRoute: Hashable {
    let entryId: UUID
    let note: TeammateAnnotation
    /// The note lies ahead of this device's place (reached through the spoiler toggle).
    let isAhead: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entryId == rhs.entryId && lhs.note.id == rhs.note.id && lhs.isAhead == rhs.isAhead
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(entryId)
        hasher.combine(note.id)
        hasher.combine(isAhead)
    }
}

struct UpdateConversationView: View {
    let route: UpdateConversationRoute
    let entry: UpdateEntryRecord
    let book: LibraryBookItem
    let center: UpdateCenter
    let onShowInBook: () -> Void

    @Environment(\.persistenceActor) private var store
    @Environment(\.shpindexSync) private var sync
    @State private var model: AnnotationThreadModel?
    @State private var teammates: [TeammateAnnotationDisplay] = []
    @State private var me: TeamMember?
    @State private var chapter: String?
    @State private var pageLabel: String?

    var body: some View {
        content
            .navigationTitle("Conversation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Show in Book", action: onShowInBook)
                        .accessibilityHint("Opens the book at this note")
                        .accessibilityIdentifier("updatesConversationShowInBook")
                }
            }
            .onAppear { center.markRead(entry.id) }
            .task { await loadThread() }
            .task(id: route) { await loadPlace() }
            // Your highlights changed (a reply saved here, or by sync): re-read them. Posted from
            // the persistence actor, so delivery hops to main before touching the model.
            .onReceive(NotificationCenter.default.publisher(for: .readerAnnotationsDidChange)
                .receive(on: DispatchQueue.main)) { _ in
                Task { await model?.reload() }
            }
            .accessibilityIdentifier("updatesConversation")
    }

    @ViewBuilder
    private var content: some View {
        if let model, let thread = model.thread(teammates: teammates, me: me) {
            AnnotationThreadView(
                thread: thread, model: model,
                onSend: { [teammates, me] in await model.send(teammates: teammates, me: me) },
                onDelete: { id in Task { await model.delete(id) } },
                header: AnyView(header),
                context: AnnotationQuoteContext.make(before: route.note.textBefore, after: route.note.textAfter),
                showsTimes: true)
        } else {
            ScrollView { header }
        }
    }

    // MARK: - Header

    private var placeLine: String? {
        let parts = [chapter, pageLabel].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(book.title)
                .font(.headline)
                .accessibilityIdentifier("updatesConversationBook")
            if let placeLine {
                Text(placeLine)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("updatesConversationPlace")
            }
            if route.isAhead {
                Text("AHEAD OF YOU")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(Color.accentColor)
                    .padding(.top, 2)
                    .accessibilityLabel("Ahead of you")
                    .accessibilityIdentifier("updatesConversationAhead")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        // One stop for VoiceOver: book, chapter, page (and the spoiler tag), before the thread.
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("updatesConversationHeader")
    }

    // MARK: - Loading

    /// Teammates' notes and you from the caches, then your highlights through the model.
    private func loadThread() async {
        let bookId = entry.bookServerId
        let (cached, stored) = await Task.detached(priority: .userInitiated) {
            guard let bookId else { return (TeamAnnotationCache.Entry?.none, TeamUpdateNoteStore.Entry?.none) }
            return (TeamAnnotationCache.standard.load(bookId: bookId), TeamUpdateNoteStore.standard.load(bookId: bookId))
        }.value
        guard !Task.isCancelled else { return }
        teammates = UpdateConversationTeam.displays(cached: cached, stored: stored, tapped: route.note)
        let account = sync?.libraryAccount
        me = UpdateConversationTeam.me(cached: cached?.current, accountId: account?.userID, accountName: account?.username)
        let model = self.model ?? AnnotationThreadModel(store: store, bookKey: book.fingerprintKey)
        self.model = model
        let source = AnnotationThreadSource.teammate(route.note.id)
        if model.source != source || !model.isLoaded { await model.open(source) }
    }

    /// Chapter first (the TOC is cached per book), then the page label.
    private func loadPlace() async {
        let note = route.note
        guard let fingerprint = DocumentFingerprint(canonicalKey: book.fingerprintKey) else { return }
        let fileURL = UpdateCenterTeamNotes.fileURL(for: book)
        let toc = await ReaderTOCFactory.buildTOCDetailed(
            format: fingerprint.format.rawValue, fileURL: fileURL, fingerprint: fingerprint)
        guard !Task.isCancelled else { return }
        if !toc.entries.isEmpty, let locator = Locator.validated(
            bookFingerprint: fingerprint, href: note.href, progression: note.progression,
            totalProgression: note.totalProgression, page: note.page) {
            chapter = ShpindexPositionOfferPrompt.chapterTitle(
                for: locator, entries: toc.entries, spineHrefs: toc.spineHrefs)
        }
        switch fingerprint.format {
        case .pdf:
            let total = await AnnotationPageIndex.pdfPageCount(fileURL: fileURL)
            guard !Task.isCancelled else { return }
            pageLabel = AnnotationPageLabel.pdf(page: note.page, totalPages: total)
        case .epub:
            let key = book.fingerprintKey
            if let cached = await AnnotationPageIndex.cachedEPUB(key: key) {
                guard !Task.isCancelled else { return }
                if let label = AnnotationPageLabel.epub(
                    map: cached.map, totalProgression: note.totalProgression, href: note.href,
                    progression: note.progression, spans: cached.spans) {
                    pageLabel = label
                    return
                }
                // The map is there but this note has no book-wide fraction and no spans are
                // cached: only a build can place it.
                guard AnnotationPageLabel.needsSpans(totalProgression: note.totalProgression),
                      cached.spans == nil else { return }
            }
            let built = await AnnotationPageIndex.buildEPUB(fileURL: fileURL, key: key)
            guard !Task.isCancelled, let built else { return }
            pageLabel = AnnotationPageLabel.epub(
                map: built.map, totalProgression: note.totalProgression, href: note.href,
                progression: note.progression, spans: built.spans)
        default:
            break
        }
    }
}
