// Purpose: Task 0227 — render de-dup. With a reply's root drawn, the reader draws one
// highlight with stacked badges ("S" becomes "S E"); with the root gone, the reply is
// a normal highlight again. EPUB through the adapter and a fake navigator, PDF
// through the renderers on a real PDFKit document.

import Foundation
import PDFKit
import ReadiumNavigator
import ReadiumShared
import Testing
import UIKit
@testable import Shpindle

@MainActor
@Suite("Annotation thread rendering (task 0227)")
struct AnnotationThreadRenderTests {

    private let sara = TeamMember(id: "aaaaaaaa-0000-4000-8000-000000000001", initial: "S", colorSlot: 1, username: "sara")
    private let bob = TeamMember(id: "bbbbbbbb-0000-4000-8000-000000000002", initial: "B", colorSlot: 2, username: "bob")
    private let me = TeamMember(id: "eeeeeeee-0000-4000-8000-000000000003", initial: "E", colorSlot: 4, username: "eli")
    private let rootId = "11111111-0000-4000-8000-00000000000a"
    private let quote = "Lorem ipsum dolor sit amet"
    private var fingerprint: DocumentFingerprint {
        DocumentFingerprint(contentSHA256: String(repeating: "f", count: 64), fileByteCount: 1, format: .epub)
    }

    private func teammate(_ id: String, by member: TeamMember, replyTo: AnnotationReplyTo? = nil, page: Int? = nil) -> TeammateAnnotationDisplay {
        TeammateAnnotationDisplay(
            annotation: TeammateAnnotation(
                id: id, userId: member.id, kind: .highlight, quote: quote, note: nil,
                href: page == nil ? "chapter1.xhtml" : nil, progression: 0.1, totalProgression: 0.1, page: page,
                textBefore: nil, textAfter: nil, replyTo: replyTo, createdAt: Date(timeIntervalSince1970: 1)),
            member: member)
    }

    private func myReply(_ id: UUID = UUID(), anchor: AnnotationAnchor? = nil, to target: AnnotationReplyTo?) -> HighlightRecord {
        let locator = Locator(
            bookFingerprint: fingerprint, href: "chapter1.xhtml", progression: 0.1, totalProgression: 0.1,
            cfi: nil, page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: quote, textContextBefore: nil, textContextAfter: nil)
        return HighlightRecord(
            highlightId: id, locator: locator, anchor: anchor, profileKey: "k", selectedText: quote,
            color: "yellow", note: "agreed", createdAt: Date(timeIntervalSince1970: 5),
            updatedAt: Date(timeIntervalSince1970: 5), replyTo: target)
    }

    private var toRoot: AnnotationReplyTo { AnnotationReplyTo(userId: sara.id, annotationId: rootId)! }

    private func badges(_ decorations: [Decoration]) -> [(id: String, config: ReadiumTeammateBadge.Config)] {
        decorations.compactMap { d in
            (d.style.config as? ReadiumTeammateBadge.Config).map { (String(d.id), $0) }
        }
    }

    // MARK: - EPUB

    @Test("EPUB: my reply folds into the teammate's highlight; badges read S then E")
    func epubFoldsMyReply() {
        let navigator = FakeDecorableNavigator()
        let adapter = ReadiumDecorationHighlightAdapter()
        adapter.attach(navigator: navigator, spineHrefs: ["chapter1.xhtml"])
        let reply = myReply(to: toRoot)
        let plain = myReply(to: nil)
        adapter.restore(records: [reply, plain], forHref: nil, using: nil)
        // Before the teammate's root is known, the reply is drawn as my highlight.
        #expect(Set(navigator.appliedByGroup[ReadiumDecorationHighlightAdapter.group]?.map(\.id) ?? [])
                == [reply.highlightId.uuidString, plain.highlightId.uuidString])

        adapter.setTeammateAnnotations([teammate(rootId, by: sara)], me: me)
        let own = navigator.appliedByGroup[ReadiumDecorationHighlightAdapter.group]?.map(\.id) ?? []
        #expect(own == [plain.highlightId.uuidString])
        let team = navigator.appliedByGroup[ReadiumDecorationHighlightAdapter.teammateGroup] ?? []
        #expect(team.filter { $0.style.id == ReadiumTeammateHighlight.styleId }.count == 1)
        let stack = badges(team)
        #expect(stack.map(\.config.initial) == ["S", "E"])
        #expect(stack.map(\.config.slot) == [0, 1])
        #expect(stack.map(\.config.hex) == [TeammateColor.hex(forSlot: 1), TeammateColor.hex(forSlot: 4)])
        // Every badge opens the root's thread.
        #expect(Set(stack.map { ReadiumDecorationHighlightAdapter.teammateAnnotationId(fromDecorationId: $0.id) })
                == [rootId])

        // The root goes away (sharing off): my reply is a normal highlight again.
        adapter.setTeammateAnnotations([], me: me)
        #expect(Set(navigator.appliedByGroup[ReadiumDecorationHighlightAdapter.group]?.map(\.id) ?? [])
                == [reply.highlightId.uuidString, plain.highlightId.uuidString])
    }

    @Test("EPUB: a teammate's reply is not drawn twice; its badge stacks on the root")
    func epubFoldsTeammateReply() {
        let navigator = FakeDecorableNavigator()
        let adapter = ReadiumDecorationHighlightAdapter()
        adapter.attach(navigator: navigator, spineHrefs: ["chapter1.xhtml"])
        let bobsId = "22222222-0000-4000-8000-00000000000b"
        adapter.setTeammateAnnotations([teammate(rootId, by: sara), teammate(bobsId, by: bob, replyTo: toRoot)], me: me)
        let team = navigator.appliedByGroup[ReadiumDecorationHighlightAdapter.teammateGroup] ?? []
        let tints = team.filter { $0.style.id == ReadiumTeammateHighlight.styleId }.map(\.id)
        #expect(tints == ["team:" + rootId])
        #expect(badges(team).map(\.config.initial) == ["S", "B"])

        // Root gone: Bob's reply is drawn as his own highlight.
        adapter.setTeammateAnnotations([teammate(bobsId, by: bob, replyTo: toRoot)], me: me)
        let alone = navigator.appliedByGroup[ReadiumDecorationHighlightAdapter.teammateGroup] ?? []
        #expect(alone.filter { $0.style.id == ReadiumTeammateHighlight.styleId }.map(\.id) == ["team:" + bobsId])
        #expect(badges(alone).map(\.config.initial) == ["B"])
    }

    @Test("EPUB: a teammate's reply to my highlight badges my highlight; the badge opens my thread")
    func epubBadgesMyRoot() throws {
        let navigator = FakeDecorableNavigator()
        let adapter = ReadiumDecorationHighlightAdapter()
        adapter.attach(navigator: navigator, spineHrefs: ["chapter1.xhtml"])
        let mine = myReply(to: nil)
        adapter.restore(records: [mine], forHref: nil, using: nil)
        let saras = teammate(
            "33333333-0000-4000-8000-00000000000c", by: sara,
            replyTo: AnnotationReplyTo(userId: me.id, annotationId: mine.highlightId.uuidString))
        adapter.setTeammateAnnotations([saras], me: me)
        #expect(navigator.appliedByGroup[ReadiumDecorationHighlightAdapter.group]?.map(\.id) == [mine.highlightId.uuidString])
        let team = navigator.appliedByGroup[ReadiumDecorationHighlightAdapter.teammateGroup] ?? []
        #expect(team.filter { $0.style.id == ReadiumTeammateHighlight.styleId }.isEmpty)
        let stack = badges(team)
        #expect(stack.map(\.config.initial) == ["S"])
        let tapId = try #require(ReadiumDecorationHighlightAdapter.teammateAnnotationId(fromDecorationId: stack[0].id))
        #expect(AnnotationThreadSource(tapId: tapId) == .own(mine.highlightId))
    }

    @Test("Badge groups take their width: a root with a reply pushes the next shared badge two slots")
    func badgeSlotWidths() {
        let slots = ReadiumDecorationHighlightAdapter.badgeSlots(
            for: [(id: "root", href: "c.xhtml", quote: "Lorem ipsum dolor", width: 2),
                  (id: "other", href: "c.xhtml", quote: "ipsum dolor", width: 1),
                  (id: "far", href: "c.xhtml", quote: "unrelated words here", width: 1)],
            spineHrefs: [])
        #expect(slots["root"] == nil)
        #expect(slots["other"] == 2)
        #expect(slots["far"] == nil)
        #expect(ReadiumDecorationHighlightAdapter.teammateAnnotationId(fromDecorationId: "team:abc:r12:badge") == "abc")
        #expect(ReadiumDecorationHighlightAdapter.teammateAnnotationId(fromDecorationId: "team:abc:badge") == "abc")
        #expect(ReadiumDecorationHighlightAdapter.teammateAnnotationId(fromDecorationId: "team:abc:rx:badge") == "abc:rx")
    }

    // MARK: - PDF

    private func pdfDocument() throws -> PDFDocument {
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 400))
        let data = renderer.pdfData { context in
            context.beginPage()
            (quote as NSString).draw(at: CGPoint(x: 20, y: 40), withAttributes: [.font: UIFont.systemFont(ofSize: 14)])
        }
        return try #require(PDFDocument(data: data))
    }

    @Test("PDF: my reply folds into the teammate's highlight, out of hit tests; badges S then E")
    func pdfFoldsMyReply() throws {
        let document = try pdfDocument()
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        view.document = document
        let own = PDFHighlightRenderer()
        own.setDocument(document)
        let teammates = PDFTeammateAnnotationRenderer()
        teammates.pdfView = view
        PDFReaderContainerView.bindOwn(teammates, to: own)

        teammates.setDisplays([teammate(rootId, by: sara, page: 0)], me: me)
        let anchor = try #require(teammates.anchor(forTeammateId: rootId))
        let replyRecord = myReply(anchor: anchor, to: toRoot)
        // Teammates (cached) drawn first, then the open's restore lands: the restore
        // itself re-folds, with no teammate poll or refresh after it (review P1).
        own.restore(records: [replyRecord], forHref: nil, using: nil)

        #expect(own.annotationMap[replyRecord.highlightId] == nil)
        #expect(own.holds(replyRecord.highlightId), "folded, not lost: a late-arrival pass must not redraw it")
        #expect(own.hiddenIds == [replyRecord.highlightId])
        let page = try #require(document.page(at: 0))
        let badgeTexts = page.annotations.filter { $0.type == "FreeText" }.compactMap(\.contents)
        #expect(badgeTexts == ["S", "E"])
        #expect(teammates.replyBadgeMap[rootId]?.count == 1)
        // The E badge opens the root's thread.
        let eBadge = try #require(teammates.replyBadgeMap[rootId]?.first)
        let hit = teammates.badgeHit(atPagePoint: CGPoint(x: eBadge.bounds.midX, y: eBadge.bounds.midY), onPage: page)
        #expect(hit?.id == rootId)

        // Root gone: the reply is drawn again as my highlight.
        teammates.setDisplays([], me: me)
        #expect(own.hiddenIds.isEmpty)
        #expect(own.annotationMap[replyRecord.highlightId]?.allSatisfy { $0.page === page } == true)
    }

    private func highlightCount(on page: PDFPage) -> Int {
        page.annotations.filter { $0.type == "Highlight" }.count
    }

    @Test("PDF: restoring again (an import, a sent reply) redraws without stacking; a delete takes all of it")
    func pdfRestoreDoesNotStack() throws {
        let document = try pdfDocument()
        let page = try #require(document.page(at: 0))
        let own = PDFHighlightRenderer()
        own.setDocument(document)
        let anchor = AnnotationAnchor.pdf(page: 0, rects: [CGRect(x: 0.05, y: 0.85, width: 0.6, height: 0.05)])
        let mine = myReply(anchor: anchor, to: nil)
        var changes = 0
        own.onChange = { changes += 1 }

        own.restore(records: [mine], forHref: nil, using: nil)
        let once = highlightCount(on: page)
        #expect(once > 0)
        own.restore(records: [mine], forHref: nil, using: nil)
        own.restore(records: [mine], forHref: nil, using: nil)
        #expect(highlightCount(on: page) == once)

        own.apply(record: mine) // drawn again (late arrival, edit)
        #expect(highlightCount(on: page) == once)

        own.remove(id: mine.highlightId)
        #expect(highlightCount(on: page) == 0, "no old copy is left behind")
        #expect(changes == 5, "every restore, apply and remove re-folds teammates")
    }

    @Test("PDF: a restore after a fold keeps the reply folded and the badges single")
    func pdfRestoreKeepsFold() throws {
        let document = try pdfDocument()
        let page = try #require(document.page(at: 0))
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        view.document = document
        let own = PDFHighlightRenderer()
        own.setDocument(document)
        let teammates = PDFTeammateAnnotationRenderer()
        teammates.pdfView = view
        PDFReaderContainerView.bindOwn(teammates, to: own)
        teammates.setDisplays([teammate(rootId, by: sara, page: 0)], me: me)
        let reply = myReply(anchor: try #require(teammates.anchor(forTeammateId: rootId)), to: toRoot)

        own.restore(records: [reply], forHref: nil, using: nil)
        let drawn = highlightCount(on: page)
        own.restore(records: [reply], forHref: nil, using: nil)

        #expect(own.hiddenIds == [reply.highlightId])
        #expect(highlightCount(on: page) == drawn, "only the teammate's highlight, once")
        #expect(page.annotations.filter { $0.type == "FreeText" }.compactMap(\.contents) == ["S", "E"])
    }
}
