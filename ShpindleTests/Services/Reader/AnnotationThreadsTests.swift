// Purpose: Task 0227 — thread assembly and the de-duplicated drawing plan: root then
// replies in created order, a missing root, replies to replies, keys per author, and
// the team feed's `reply_to` parsing.

import Foundation
import Testing
@testable import Shpindle

@Suite("Annotation threads (task 0227)")
struct AnnotationThreadsTests {

    private let fingerprint = DocumentFingerprint(
        contentSHA256: String(repeating: "c", count: 64), fileByteCount: 10, format: .epub)
    private let sara = TeamMember(id: "aaaaaaaa-0000-4000-8000-000000000001", initial: "S", colorSlot: 1, username: "sara")
    private let bob = TeamMember(id: "bbbbbbbb-0000-4000-8000-000000000002", initial: "B", colorSlot: 2, username: "bob")
    private let me = TeamMember(id: "eeeeeeee-0000-4000-8000-000000000003", initial: "E", colorSlot: 4, username: "eli")
    private let rootId = "11111111-0000-4000-8000-00000000000a"

    private func teammate(
        _ id: String, by member: TeamMember, replyTo: AnnotationReplyTo? = nil, at seconds: Double? = nil,
        note: String? = nil
    ) -> TeammateAnnotationDisplay {
        TeammateAnnotationDisplay(
            annotation: TeammateAnnotation(
                id: id, userId: member.id, kind: .highlight, quote: "the shared line", note: note,
                href: "OEBPS/ch1.xhtml", progression: 0.2, totalProgression: 0.1, page: nil,
                textBefore: nil, textAfter: nil, replyTo: replyTo,
                createdAt: seconds.map { Date(timeIntervalSince1970: $0) }),
            member: member)
    }

    private func own(_ id: UUID = UUID(), replyTo: AnnotationReplyTo? = nil, at seconds: Double, note: String? = "mine") -> HighlightRecord {
        let locator = Locator(
            bookFingerprint: fingerprint, href: "OEBPS/ch1.xhtml", progression: 0.2, totalProgression: 0.1,
            cfi: nil, page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: "the shared line", textContextBefore: nil, textContextAfter: nil)
        return HighlightRecord(
            highlightId: id, locator: locator, anchor: nil, profileKey: "k", selectedText: "the shared line",
            color: "yellow", note: note, createdAt: Date(timeIntervalSince1970: seconds),
            updatedAt: Date(timeIntervalSince1970: seconds), replyTo: replyTo)
    }

    private func reply(to member: TeamMember, _ id: String) -> AnnotationReplyTo {
        AnnotationReplyTo(userId: member.id, annotationId: id)!
    }

    @Test("A teammate root, then replies (yours and other teammates') oldest first")
    func rootThenRepliesInCreatedOrder() throws {
        let mine = own(replyTo: reply(to: sara, rootId), at: 300)
        let bobs = teammate("22222222-0000-4000-8000-00000000000b", by: bob, replyTo: reply(to: sara, rootId), at: 200)
        let items = AnnotationThreads.items(
            own: [mine], teammates: [teammate(rootId, by: sara, at: 100, note: "look"), bobs], me: me)

        for tapped in [AnnotationThreadSource.teammate(rootId), .own(mine.highlightId), .teammate(bobs.id)] {
            let thread = try #require(AnnotationThreads.thread(containing: tapped, in: items))
            #expect(thread.root?.source == .teammate(rootId))
            #expect(thread.root?.note == "look")
            #expect(thread.replies.map(\.source) == [.teammate(bobs.id), .own(mine.highlightId)])
            #expect(thread.replies.map(\.author.label) == ["bob", "You"])
            #expect(thread.replyTarget == reply(to: sara, rootId))
        }
    }

    @Test("A lone teammate highlight opens as a thread of one, ready for a first reply")
    func loneRoot() throws {
        let items = AnnotationThreads.items(own: [], teammates: [teammate(rootId, by: sara, at: 1)], me: me)
        let thread = try #require(AnnotationThreads.thread(containing: .teammate(rootId), in: items))
        #expect(thread.head?.source == .teammate(rootId))
        #expect(thread.tail.isEmpty)
        #expect(thread.replyTarget == reply(to: sara, rootId))
        #expect(AnnotationThreads.renderPlan(for: items) == .empty)
    }

    @Test("Missing root: the reply heads its thread, new replies still point at the root, and it is drawn")
    func missingRoot() throws {
        let gone = reply(to: sara, rootId)
        let mine = own(replyTo: gone, at: 300)
        let bobs = teammate("22222222-0000-4000-8000-00000000000b", by: bob, replyTo: gone, at: 200)
        let items = AnnotationThreads.items(own: [mine], teammates: [bobs], me: me)
        let thread = try #require(AnnotationThreads.thread(containing: .own(mine.highlightId), in: items))
        #expect(thread.root == nil)
        #expect(thread.head?.source == .teammate(bobs.id))
        #expect(thread.tail.map(\.source) == [.own(mine.highlightId)])
        #expect(thread.replyTarget == gone)
        // Each drawn as a standalone highlight.
        #expect(AnnotationThreads.renderPlan(for: items) == .empty)
    }

    @Test("A reply to a reply belongs to (and replies go to) the root")
    func replyOfAReplyPointsAtTheRoot() throws {
        let bobsId = "22222222-0000-4000-8000-00000000000b"
        let bobs = teammate(bobsId, by: bob, replyTo: reply(to: sara, rootId), at: 200)
        // Another client pointed at Bob's reply instead of the root.
        let stray = own(replyTo: reply(to: bob, bobsId), at: 300)
        let items = AnnotationThreads.items(own: [stray], teammates: [teammate(rootId, by: sara, at: 100), bobs], me: me)
        let thread = try #require(AnnotationThreads.thread(containing: .own(stray.highlightId), in: items))
        #expect(thread.root?.source == .teammate(rootId))
        #expect(thread.replies.map(\.source) == [.teammate(bobsId), .own(stray.highlightId)])
        #expect(thread.replyTarget == reply(to: sara, rootId))
    }

    @Test("A cycle of replies ends without hanging")
    func cycleTerminates() {
        let a = "aaaaaaaa-1111-4000-8000-000000000001", b = "bbbbbbbb-1111-4000-8000-000000000002"
        let items = AnnotationThreads.items(own: [], teammates: [
            teammate(a, by: sara, replyTo: reply(to: bob, b), at: 1),
            teammate(b, by: bob, replyTo: reply(to: sara, a), at: 2),
        ], me: me)
        #expect(AnnotationThreads.thread(containing: .teammate(a), in: items) != nil)
        _ = AnnotationThreads.renderPlan(for: items)
    }

    @Test("Roots are keyed by author: the same id from another user is not the root")
    func keyIncludesAuthor() throws {
        // Bob's row shares the id Sara's reply names, but Sara named herself as the author.
        let items = AnnotationThreads.items(own: [], teammates: [
            teammate(rootId, by: bob, at: 1),
            teammate("33333333-0000-4000-8000-00000000000c", by: sara, replyTo: reply(to: sara, rootId), at: 2),
        ], me: me)
        let thread = try #require(AnnotationThreads.thread(containing: .teammate(rootId), in: items))
        #expect(thread.replies.isEmpty)
        #expect(AnnotationThreads.renderPlan(for: items) == .empty)
    }

    @Test("My root: a teammate's reply to it is found by my user id")
    func myRootWithATeammateReply() throws {
        let root = own(at: 100, note: nil)
        let saras = teammate(
            "44444444-0000-4000-8000-00000000000d", by: sara,
            replyTo: reply(to: me, root.highlightId.uuidString), at: 200, note: "nice")
        let items = AnnotationThreads.items(own: [root], teammates: [saras], me: me)
        let thread = try #require(AnnotationThreads.thread(containing: .teammate(saras.id), in: items))
        #expect(thread.root?.source == .own(root.highlightId))
        #expect(thread.root?.author.isMe == true)
        let plan = AnnotationThreads.renderPlan(for: items)
        #expect(plan.hiddenTeammates == [saras.id])
        #expect(plan.replyBadges[.own(root.highlightId)]?.map(\.initial) == ["S"])
    }

    @Test("Drawing: with the root here, replies are hidden and their badges stack on the root")
    func renderPlanDeDuplicates() {
        let mine = own(replyTo: reply(to: sara, rootId), at: 300)
        let bobs = teammate("22222222-0000-4000-8000-00000000000b", by: bob, replyTo: reply(to: sara, rootId), at: 200)
        let plan = AnnotationThreads.renderPlan(
            own: [mine, own(at: 50)], teammates: [teammate(rootId, by: sara, at: 100), bobs], me: me)
        #expect(plan.hiddenOwn == [mine.highlightId])
        #expect(plan.hiddenTeammates == [bobs.id])
        #expect(plan.replyBadges[.teammate(rootId)]?.map(\.initial) == ["B", "E"])
        #expect(plan.replyBadges[.teammate(rootId)]?.map(\.colorSlot) == [2, 4])
        #expect(plan.isHidden(.own(mine.highlightId)))
        #expect(!plan.isHidden(.teammate(rootId)))
    }

    @Test("Signed out, my badge falls back to a letter and grey; my rows never match a teammate's reply")
    func signedOut() {
        #expect(AnnotationThreads.author(me: nil).initial == "Y")
        #expect(AnnotationThreads.author(me: nil).colorSlot == -1)
        let root = own(at: 100)
        let saras = teammate("44444444-0000-4000-8000-00000000000d", by: sara,
                             replyTo: reply(to: me, root.highlightId.uuidString), at: 200)
        #expect(AnnotationThreads.renderPlan(own: [root], teammates: [saras], me: nil) == .empty)
    }

    @Test("Tap ids round-trip for yours and teammates'")
    func tapIds() {
        let id = UUID()
        #expect(AnnotationThreadSource(tapId: AnnotationThreadSource.own(id).tapId) == .own(id))
        #expect(AnnotationThreadSource(tapId: rootId) == .teammate(rootId))
        #expect(AnnotationThreadSource(tapId: "own-not-a-uuid") == .teammate("own-not-a-uuid"))
    }

    @Test("The team feed parses reply_to, the created time and colour; old caches still decode")
    func teamWireReplyTo() throws {
        let json = """
        {"annotations":[
          {"id":"\(rootId)","user_id":"\(sara.id)","kind":"highlight","color":"pink",
           "locator":{"href":"OEBPS/ch1.xhtml","locations":{"progression":0.2},"text":{"highlight":"words"}},
           "reply_to":null,"created_at":"2026-12-15T10:00:00Z"},
          {"id":"22222222-0000-4000-8000-00000000000b","user_id":"\(bob.id)","kind":"highlight",
           "locator":{"href":"OEBPS/ch1.xhtml","locations":{"progression":0.2},"text":{"highlight":"words"}},
           "reply_to":{"user_id":"\(sara.id.uppercased())","annotation_id":"\(rootId)"},
           "client_created_at":"2026-12-15T11:00:00Z","created_at":"2026-12-15T12:00:00Z"},
          {"id":"33333333-0000-4000-8000-00000000000c","user_id":"\(bob.id)","kind":"note",
           "locator":{"href":"OEBPS/ch1.xhtml","text":{"highlight":"words"}},
           "reply_to":{"user_id":"\(sara.id)"}}
        ]}
        """
        let items = try #require(ShpindexTeamWire.annotations(from: Data(json.utf8), fingerprintIsPDF: false)?.items)
        #expect(items.count == 3)
        #expect(items[0].replyTo == nil)
        #expect(items[0].color == "pink")
        #expect(items[0].createdAt == ShpindexWireDate.parse("2026-12-15T10:00:00Z"))
        #expect(items[1].replyTo == reply(to: sara, rootId))
        #expect(items[1].createdAt == ShpindexWireDate.parse("2026-12-15T11:00:00Z"))
        #expect(items[2].replyTo == nil) // half-set reference

        // A cache written before 0227 has none of the new keys.
        let old = #"{"members":[],"annotations":[{"id":"x","userId":"u","kind":"highlight","quote":"q"}]}"#
        let entry = try JSONDecoder().decode(TeamAnnotationCache.Entry.self, from: Data(old.utf8))
        #expect(entry.annotations.first?.replyTo == nil)
        // And a new one round-trips.
        let saved = try JSONEncoder().encode(TeamAnnotationCache.Entry(members: [sara], annotations: items))
        #expect(try JSONDecoder().decode(TeamAnnotationCache.Entry.self, from: saved).annotations == items)
    }
}
