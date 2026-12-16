// Purpose: Task 0227 — replies in the Highlights list: grouped right under their
// root when it is listed (in created order), left in place when it is not, and
// labelled "↳ reply to Sara".

import Foundation
import Testing
@testable import Shpindle

@Suite("Merged list: replies (task 0227)")
struct MergedAnnotationListReplyTests {

    private let fingerprint = DocumentFingerprint(
        contentSHA256: String(repeating: "d", count: 64), fileByteCount: 10, format: .epub)
    private let sara = TeamMember(id: "aaaaaaaa-0000-4000-8000-000000000001", initial: "S", colorSlot: 1, username: "Sara")
    private let bob = TeamMember(id: "bbbbbbbb-0000-4000-8000-000000000002", initial: "B", colorSlot: 2, username: "bob")
    private let rootId = "11111111-0000-4000-8000-00000000000a"

    private func teammate(_ id: String, by member: TeamMember, at progression: Double,
                          replyTo: AnnotationReplyTo? = nil, created: Double = 0) -> TeammateAnnotationDisplay {
        TeammateAnnotationDisplay(
            annotation: TeammateAnnotation(
                id: id, userId: member.id, kind: .highlight, quote: "q\(id.prefix(2))", note: nil,
                href: "OEBPS/ch1.xhtml", progression: progression, totalProgression: progression, page: nil,
                textBefore: nil, textAfter: nil, replyTo: replyTo, createdAt: Date(timeIntervalSince1970: created)),
            member: member)
    }

    private func own(at progression: Double, replyTo: AnnotationReplyTo? = nil, created: Double) -> HighlightRecord {
        let locator = Locator(
            bookFingerprint: fingerprint, href: "OEBPS/ch1.xhtml", progression: progression,
            totalProgression: progression, cfi: nil, page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil,
            charRangeEndUTF16: nil, textQuote: "mine", textContextBefore: nil, textContextAfter: nil)
        return HighlightRecord(
            highlightId: UUID(), locator: locator, anchor: nil, profileKey: "k", selectedText: "mine", color: "yellow",
            note: "n", createdAt: Date(timeIntervalSince1970: created), updatedAt: Date(timeIntervalSince1970: created),
            replyTo: replyTo)
    }

    private var toRoot: AnnotationReplyTo { AnnotationReplyTo(userId: sara.id, annotationId: rootId)! }

    @Test("Replies sit right under their root, oldest first, even when they sort elsewhere")
    func groupedUnderRoot() {
        let root = teammate(rootId, by: sara, at: 0.5, created: 100)
        let before = teammate("22222222-0000-4000-8000-00000000000b", by: bob, at: 0.1, created: 50)
        // My reply's own spot sorts before the root (a slightly different progression).
        let mine = own(at: 0.49, replyTo: toRoot, created: 300)
        let bobs = teammate("33333333-0000-4000-8000-00000000000c", by: bob, at: 0.9, replyTo: toRoot, created: 200)
        let after = own(at: 0.7, created: 10)
        let rows = MergedAnnotationList.rows(
            highlights: [mine, after], annotations: [], teammates: [root, before, bobs],
            filter: .all, person: .all, presenceEnabled: true)
        #expect(rows.map(\.id) == [
            before.decorationId, root.decorationId, bobs.decorationId, mine.highlightId.uuidString,
            after.highlightId.uuidString,
        ])
    }

    @Test("A reply whose root is not listed stays where it sorts")
    func orphanStays() {
        let mine = own(at: 0.4, replyTo: toRoot, created: 300)
        let other = teammate("22222222-0000-4000-8000-00000000000b", by: bob, at: 0.1)
        let rows = MergedAnnotationList.rows(
            highlights: [mine], annotations: [], teammates: [other],
            filter: .all, person: .all, presenceEnabled: true)
        #expect(rows.map(\.id) == [other.decorationId, mine.highlightId.uuidString])
        // "Mine" only: the teammate root is filtered out, my reply is still listed.
        let mineOnly = MergedAnnotationList.rows(
            highlights: [mine], annotations: [], teammates: [teammate(rootId, by: sara, at: 0.5)],
            filter: .all, person: .mine, presenceEnabled: true)
        #expect(mineOnly.map(\.id) == [mine.highlightId.uuidString])
    }

    @Test("A teammate root id from another author is not the root")
    func authorMatters() {
        let impostor = teammate(rootId, by: bob, at: 0.5)
        let mine = own(at: 0.1, replyTo: toRoot, created: 1)
        let rows = MergedAnnotationList.rows(
            highlights: [mine], annotations: [], teammates: [impostor],
            filter: .all, person: .all, presenceEnabled: true)
        #expect(rows.map(\.id) == [mine.highlightId.uuidString, impostor.decorationId])
    }

    @Test("Reply label names the root's author, or says yours / a teammate")
    func replyLabel() {
        let root = teammate(rootId, by: sara, at: 0.5)
        #expect(MergedAnnotationList.withReplyLabel("Ch 1", replyTo: toRoot, own: [], teammates: [root])
                == "\u{21B3} reply to Sara \u{00B7} Ch 1")
        #expect(MergedAnnotationList.withReplyLabel("", replyTo: toRoot, own: [], teammates: [])
                == "\u{21B3} reply to a teammate")
        let mine = own(at: 0.2, created: 1)
        let toMine = AnnotationReplyTo(userId: bob.id, annotationId: mine.highlightId.uuidString)
        #expect(MergedAnnotationList.withReplyLabel("x", replyTo: toMine, own: [mine], teammates: [])
                == "\u{21B3} reply to your highlight \u{00B7} x")
        #expect(MergedAnnotationList.withReplyLabel("x", replyTo: nil, own: [], teammates: [root]) == "x")
    }
}
