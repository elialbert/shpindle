// Purpose: Task 0227 — state and actions of the thread sheet: which thread is open,
// your highlights in this book (so your replies show), and send / edit / delete of
// your replies. The teammates' side is read live from the reader's controller.
//
// Key decisions:
// - A reply copies its root's spot (locator with the quote and context, PDF anchor
//   when the page has one) and colour; its text is the note. It always names the
//   root, even when opened from a reply or when the root is gone.
// - Every load and send is tagged with the open generation: a result that lands
//   after the sheet closed or switched threads is dropped, never shown.
// - A failed send keeps the typed text and says so; nothing is half-saved.
//
// @coordinates-with: AnnotationThreadSheet.swift, AnnotationThreads.swift,
//   PersistenceActor+HighlightReplies.swift

import Foundation
import Observation

typealias AnnotationThreadStore = HighlightPersisting & HighlightReplyPersisting

@MainActor
@Observable
final class AnnotationThreadModel: Identifiable {
    /// The annotation that was tapped (any member of the thread).
    private(set) var source: AnnotationThreadSource?
    /// Your highlights in this book, as last loaded.
    private(set) var own: [HighlightRecord] = []
    private(set) var isLoaded = false
    private(set) var isSending = false
    private(set) var errorMessage: String?
    /// Your reply being edited in the field, if any.
    private(set) var editing: UUID?
    var draft = ""

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let store: (any AnnotationThreadStore)?
    @ObservationIgnored private let bookKey: String

    init(store: (any AnnotationThreadStore)?, bookKey: String) {
        self.store = store
        self.bookKey = bookKey
    }

    var isOpen: Bool { source != nil }

    /// Opens the thread of `source`. Your highlights load first; the sheet shows
    /// once they are in (or at once when they cannot load). False when another
    /// open or a close came first (this result is stale and was dropped).
    @discardableResult
    func open(_ source: AnnotationThreadSource) async -> Bool {
        generation += 1
        let token = generation
        self.source = source
        draft = ""
        editing = nil
        errorMessage = nil
        isLoaded = false
        let rows = (try? await store?.fetchHighlights(forBookWithKey: bookKey)) ?? []
        guard token == generation else { return false }
        own = rows
        isLoaded = true
        return true
    }

    func close() {
        generation += 1
        source = nil
        own = []
        isLoaded = false
        isSending = false
        draft = ""
        editing = nil
        errorMessage = nil
    }

    /// Refreshes your highlights (a sync or another screen changed them).
    func reload() async {
        guard source != nil else { return }
        let token = generation
        guard let rows = try? await store?.fetchHighlights(forBookWithKey: bookKey), token == generation else { return }
        own = rows
    }

    func thread(teammates: [TeammateAnnotationDisplay], me: TeamMember?) -> AnnotationThread? {
        guard let source, isLoaded else { return nil }
        return AnnotationThreads.thread(
            containing: source, in: AnnotationThreads.items(own: own, teammates: teammates, me: me))
    }

    var canSend: Bool {
        !isSending && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Send

    /// Sends the draft: a new reply, or the edit of `editing`. Returns true when saved.
    @discardableResult
    func send(
        teammates: [TeammateAnnotationDisplay], me: TeamMember?,
        pdfAnchor: @MainActor (String) -> AnnotationAnchor? = { _ in nil }
    ) async -> Bool {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend, let store, let thread = thread(teammates: teammates, me: me) else { return false }
        let token = generation
        isSending = true
        errorMessage = nil
        defer { if token == generation { isSending = false } }
        do {
            if let id = editing {
                try await store.updateHighlightNote(highlightId: id, note: text)
            } else {
                guard let target = thread.replyTarget,
                      let spot = replySpot(for: thread, teammates: teammates, pdfAnchor: pdfAnchor) else {
                    if token == generation { errorMessage = "This highlight can't take replies." }
                    return false
                }
                _ = try await store.addReplyHighlight(
                    replyTo: target, locator: spot.locator, anchor: spot.anchor, selectedText: spot.quote,
                    color: spot.color, note: text, toBookWithKey: bookKey)
                // Redraw: the new reply folds into its root's highlight.
                NotificationCenter.default.post(name: .readerHighlightsDidImport, object: nil)
            }
        } catch {
            if token == generation { errorMessage = "Couldn't save your reply. Try again." }
            return false
        }
        guard token == generation else { return true }
        draft = ""
        editing = nil
        await reload()
        return true
    }

    // MARK: - Your replies

    func beginEditing(_ id: UUID) {
        guard let record = own.first(where: { $0.highlightId == id }) else { return }
        editing = id
        draft = record.note ?? ""
        errorMessage = nil
    }

    func cancelEditing() {
        editing = nil
        draft = ""
    }

    func delete(_ id: UUID) async {
        guard let store else { return }
        let token = generation
        do {
            try await store.removeHighlight(highlightId: id)
        } catch {
            if token == generation { errorMessage = "Couldn't delete your reply." }
            return
        }
        NotificationCenter.default.post(name: .readerHighlightRemoved, object: id.uuidString)
        guard token == generation else { return }
        if editing == id { cancelEditing() }
        own.removeAll { $0.highlightId == id }
    }

    // MARK: - Where a reply goes

    struct ReplySpot {
        let locator: Locator
        let anchor: AnnotationAnchor?
        let quote: String
        let color: String
    }

    /// The root's spot, or (root gone) the thread's earliest reply's.
    func replySpot(
        for thread: AnnotationThread, teammates: [TeammateAnnotationDisplay],
        pdfAnchor: @MainActor (String) -> AnnotationAnchor?
    ) -> ReplySpot? {
        guard let head = thread.head else { return nil }
        switch head.source {
        case .own(let id):
            guard let record = own.first(where: { $0.highlightId == id }) else { return nil }
            return ReplySpot(locator: record.locator, anchor: record.anchor, quote: record.selectedText, color: record.color)
        case .teammate(let id):
            guard let display = teammates.first(where: { $0.annotation.id == id }),
                  let locator = MergedAnnotationList.jumpLocator(for: display, bookFingerprintKey: bookKey)
            else { return nil }
            let color = display.annotation.color.flatMap { NamedHighlightColor(rawValue: $0)?.rawValue }
                ?? NamedHighlightColor.yellow.rawValue
            return ReplySpot(locator: locator, anchor: pdfAnchor(id), quote: display.annotation.quote, color: color)
        }
    }
}
