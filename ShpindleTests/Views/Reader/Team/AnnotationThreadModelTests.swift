// Purpose: Task 0227 — the thread sheet's model against a real store: a reply copies
// the root's spot and names the root (also from a reply, also with the root gone),
// edits and deletes your reply, keeps the text on failure, and drops results that
// land after the sheet closed or moved to another thread.

import Foundation
import Testing
@testable import Shpindle

@MainActor
@Suite("Annotation thread model (task 0227)")
struct AnnotationThreadModelTests {

    private let sara = TeamMember(id: "aaaaaaaa-0000-4000-8000-000000000001", initial: "S", colorSlot: 1, username: "sara")
    private let me = TeamMember(id: "eeeeeeee-0000-4000-8000-000000000003", initial: "E", colorSlot: 4, username: "eli")
    private let rootId = "11111111-0000-4000-8000-00000000000a"

    private func setUp() async throws -> (PersistenceActor, String) {
        let store = try PersistenceTestHelper.makePersistence()
        let key = try await PersistenceTestHelper.insertBook(persistence: store)
        return (store, key)
    }

    private func root(color: String? = "green", page: Int? = nil) -> TeammateAnnotationDisplay {
        TeammateAnnotationDisplay(
            annotation: TeammateAnnotation(
                id: rootId, userId: sara.id, kind: .highlight, quote: "the shared line", note: "look at this",
                href: page == nil ? "OEBPS/ch1.xhtml" : nil, progression: 0.25, totalProgression: 0.1, page: page,
                textBefore: "before ", textAfter: " after", replyTo: nil,
                createdAt: Date(timeIntervalSince1970: 100), color: color),
            member: sara)
    }

    @Test("Sending replies to the root: copies its spot, quote and colour; the text is the note")
    func sendCreatesAReplyAtTheRoot() async throws {
        let (store, key) = try await setUp()
        let model = AnnotationThreadModel(store: store, bookKey: key)
        await model.open(.teammate(rootId))
        #expect(model.thread(teammates: [root()], me: me)?.root?.source == .teammate(rootId))
        #expect(!model.canSend)
        model.draft = "  I agree  "
        #expect(model.canSend)
        #expect(await model.send(teammates: [root()], me: me))
        #expect(model.draft.isEmpty)

        let rows = try await store.fetchHighlights(forBookWithKey: key)
        let reply = try #require(rows.first)
        #expect(rows.count == 1)
        #expect(reply.replyTo == AnnotationReplyTo(userId: sara.id, annotationId: rootId))
        #expect(reply.note == "I agree")
        #expect(reply.selectedText == "the shared line")
        #expect(reply.color == "green")
        #expect(reply.locator.href == "OEBPS/ch1.xhtml")
        #expect(reply.locator.textQuote == "the shared line")
        #expect(reply.locator.textContextBefore == "before ")
        #expect(reply.locator.textContextAfter == " after")
        // The thread now lists it, as yours.
        let thread = try #require(model.thread(teammates: [root()], me: me))
        #expect(thread.replies.map(\.source) == [.own(reply.highlightId)])
        #expect(thread.replies.first?.author.isMe == true)
    }

    @Test("An unknown colour falls back to yellow; PDF takes the drawn rects as its anchor")
    func colourFallbackAndPDFAnchor() async throws {
        let store = try PersistenceTestHelper.makePersistence()
        let key = try await PersistenceTestHelper.insertBook(persistence: store)
        // A PDF book: same store, PDF fingerprint.
        let pdf = PersistenceTestHelper.makeFingerprint(sha: String(repeating: "b", count: 64), format: .pdf)
        _ = try await store.insertBook(BookRecord(
            fingerprintKey: pdf.canonicalKey, title: "P", author: nil, coverImagePath: nil,
            fingerprint: pdf, provenance: PersistenceTestHelper.makeProvenance(), addedAt: Date()))
        _ = key
        let model = AnnotationThreadModel(store: store, bookKey: pdf.canonicalKey)
        let pdfRoot = root(color: "chartreuse", page: 3)
        await model.open(.teammate(rootId))
        model.draft = "page reply"
        let anchor = AnnotationAnchor.pdf(page: 3, rects: [CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.02)])
        #expect(await model.send(teammates: [pdfRoot], me: me, pdfAnchor: { $0 == rootId ? anchor : nil }))
        let reply = try #require(try await store.fetchHighlights(forBookWithKey: pdf.canonicalKey).first)
        #expect(reply.color == "yellow")
        #expect(reply.anchor == anchor)
        #expect(reply.locator.page == 3)
    }

    @Test("Opened from a reply, a new reply still names the root; with the root gone too")
    func replyFromAReplyNamesTheRoot() async throws {
        let (store, key) = try await setUp()
        let model = AnnotationThreadModel(store: store, bookKey: key)
        await model.open(.teammate(rootId))
        model.draft = "first"
        _ = await model.send(teammates: [root()], me: me)
        let first = try #require(try await store.fetchHighlights(forBookWithKey: key).first)

        // Root no longer shared: the thread opens from my reply, headed by it.
        await model.open(.own(first.highlightId))
        let orphan = try #require(model.thread(teammates: [], me: me))
        #expect(orphan.root == nil)
        #expect(orphan.head?.source == .own(first.highlightId))
        model.draft = "second"
        #expect(await model.send(teammates: [], me: me))
        let rows = try await store.fetchHighlights(forBookWithKey: key)
        #expect(rows.count == 2)
        #expect(Set(rows.compactMap(\.replyTo)) == [AnnotationReplyTo(userId: sara.id, annotationId: rootId)!])
        // The copy came from my first reply's spot.
        #expect(rows.allSatisfy { $0.locator.href == "OEBPS/ch1.xhtml" && $0.selectedText == "the shared line" })
    }

    @Test("Edit and delete your reply from the thread")
    func editAndDelete() async throws {
        let (store, key) = try await setUp()
        let model = AnnotationThreadModel(store: store, bookKey: key)
        await model.open(.teammate(rootId))
        model.draft = "typo"
        _ = await model.send(teammates: [root()], me: me)
        let id = try #require(try await store.fetchHighlights(forBookWithKey: key).first?.highlightId)

        model.beginEditing(id)
        #expect(model.editing == id)
        #expect(model.draft == "typo")
        model.draft = "fixed"
        #expect(await model.send(teammates: [root()], me: me))
        #expect(model.editing == nil)
        let rows = try await store.fetchHighlights(forBookWithKey: key)
        #expect(rows.map(\.note) == ["fixed"])
        #expect(rows.first?.replyTo != nil) // editing never touches reply_to

        await model.delete(id)
        #expect(try await store.fetchHighlights(forBookWithKey: key).isEmpty)
        #expect(model.thread(teammates: [root()], me: me)?.replies.isEmpty == true)
    }

    @Test("A failed send keeps the text and says so")
    func failedSendKeepsTheText() async throws {
        let store = try PersistenceTestHelper.makePersistence() // no book: the create throws
        let model = AnnotationThreadModel(store: store, bookKey: PersistenceTestHelper.makeFingerprint().canonicalKey)
        await model.open(.teammate(rootId))
        model.draft = "keep me"
        #expect(await model.send(teammates: [root()], me: me) == false)
        #expect(model.draft == "keep me")
        #expect(model.errorMessage != nil)
        #expect(!model.isSending)
    }

    @Test("A tap on something no longer here opens nothing; closing drops state")
    func staleAndClose() async throws {
        let (store, key) = try await setUp()
        let model = AnnotationThreadModel(store: store, bookKey: key)
        await model.open(.teammate("gone"))
        #expect(model.thread(teammates: [root()], me: me) == nil)
        await model.open(.teammate(rootId))
        model.draft = "half typed"
        model.close()
        #expect(!model.isOpen)
        #expect(model.draft.isEmpty)
        #expect(model.thread(teammates: [root()], me: me) == nil)
    }
}
