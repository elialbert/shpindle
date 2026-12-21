// Task 0248: the pure parts of the Updates conversation: quote context, resource spans,
// the thread's teammates and "me".

import Foundation
import Testing
@testable import Shpindle

@Suite("UpdateConversation")
struct UpdateConversationTests {

    // MARK: Context

    @Test func contextKeepsTheLastTwoSentencesBeforeAndFirstTwoAfter() {
        let context = AnnotationQuoteContext.make(
            before: "One. Two is here. Three leads in to",
            after: "and so it ends. Five. Six.")
        #expect(context?.before == "\u{2026}Two is here. Three leads in to")
        #expect(context?.after == "and so it ends. Five.\u{2026}")
    }

    @Test func shortContextIsKeptWhole() {
        let context = AnnotationQuoteContext.make(before: "  It was\n late, and ", after: nil)
        #expect(context == AnnotationQuoteContext(before: "It was late, and", after: nil))
    }

    @Test func noTextMeansNoContext() {
        #expect(AnnotationQuoteContext.make(before: nil, after: "   ") == nil)
    }

    @Test func longContextIsCutAtAWord() {
        let words = Array(repeating: "word", count: 100).joined(separator: " ")
        let context = AnnotationQuoteContext.make(before: words, after: words)
        let before = context?.before ?? ""
        let after = context?.after ?? ""
        #expect(before.hasPrefix("\u{2026}word"))
        #expect(after.hasSuffix("word\u{2026}"))
        #expect(before.count <= AnnotationQuoteContext.maxSideLength + 1)
        #expect(after.count <= AnnotationQuoteContext.maxSideLength + 1)
    }

    // MARK: Spans and labels

    private let spans = ReaderResourceSpans(resources: [
        (href: "OEBPS/one.xhtml", fractions: [0, 0.2]),
        (href: "OEBPS/two.xhtml", fractions: [0.4, 0.6, 0.8]),
    ])

    @Test func spansPlaceAProgressionWithinItsResource() {
        #expect(spans.spans.map(\.end) == [0.4, 1])
        #expect(spans.fraction(href: "OEBPS/two.xhtml", progression: 0.5) == 0.7)
        // Stored hrefs come OPF-relative or with a fragment.
        #expect(spans.fraction(href: "one.xhtml#p2", progression: 0.5) == 0.2)
        #expect(spans.fraction(href: "missing.xhtml", progression: 0.5) == nil)
    }

    @Test func epubLabelUsesTheReadersTitleAtTheNotesFraction() {
        let map = ReaderPageMap.positions(fractions: [0, 0.2, 0.4, 0.6, 0.8])
        #expect(AnnotationPageLabel.epub(map: map, totalProgression: 0.65, href: nil, progression: nil)
                == map.title(forFraction: 0.65))
        #expect(AnnotationPageLabel.epub(map: map, totalProgression: 0.65, href: nil, progression: nil) == "Page 4 of 5")
        // No book-wide fraction: the span places it.
        #expect(AnnotationPageLabel.epub(
            map: map, totalProgression: nil, href: "two.xhtml", progression: 0.5, spans: spans) == "Page 4 of 5")
        #expect(AnnotationPageLabel.epub(map: map, totalProgression: nil, href: "two.xhtml", progression: 0.5) == nil)
        #expect(AnnotationPageLabel.epub(map: nil, totalProgression: 0.5, href: nil, progression: nil) == nil)
    }

    @Test func pdfLabelMatchesTheBottomBar() {
        #expect(AnnotationPageLabel.pdf(page: 2, totalPages: 6)
                == PDFProgressHelper.pageLabel(currentPageIndex: 2, totalPages: 6))
        #expect(AnnotationPageLabel.pdf(page: 6, totalPages: 6) == nil)
        #expect(AnnotationPageLabel.pdf(page: nil, totalPages: 6) == nil)
    }

    // MARK: Thread inputs

    private func note(_ id: String, user: String = "u-sara", text: String? = nil, replyTo: AnnotationReplyTo? = nil) -> TeammateAnnotation {
        TeammateAnnotation(
            id: id, userId: user, kind: .note, quote: "q", note: text, href: "a.xhtml", progression: 0.1,
            totalProgression: 0.1, page: nil, textBefore: nil, textAfter: nil, replyTo: replyTo)
    }

    @Test func displaysMergeBothCachesWithThePullWinningAndKeepTheTappedNote() {
        let member = TeamMember(id: "u-sara", initial: "S", colorSlot: 2, username: "sara")
        let cached = TeamAnnotationCache.Entry(members: [member], annotations: [note("a", text: "old"), note("b")])
        let stored = TeamUpdateNoteStore.Entry(annotations: [note("a", text: "edited"), note("c", user: "u-ben")],
                                               names: ["u-ben": "Ben"])
        let tapped = note("d")
        let displays = UpdateConversationTeam.displays(cached: cached, stored: stored, tapped: tapped)
        #expect(displays.map(\.id) == ["a", "b", "c", "d"])
        #expect(displays.first?.annotation.note == "edited")
        #expect(displays.first?.member == member)
        #expect(displays[2].member == TeamMember(id: "u-ben", initial: "B", colorSlot: -1, username: "Ben"))
    }

    @Test func aReplyToMyNoteFindsItsRootThroughMe() throws {
        let myId = "EEEEEEEE-0000-4000-8000-0000000000E1"
        let me = UpdateConversationTeam.me(cached: nil, accountId: myId, accountName: "eli")
        #expect(me == TeamMember(id: myId.lowercased(), initial: "E", colorSlot: -1, username: "eli"))
        let rootId = UUID()
        let replyTo = try #require(AnnotationReplyTo(userId: myId, annotationId: rootId.uuidString))
        let reply = note("r", text: "Agreed", replyTo: replyTo)
        let displays = UpdateConversationTeam.displays(cached: nil, stored: nil, tapped: reply)
        let fingerprint = DocumentFingerprint(
            contentSHA256: String(repeating: "a", count: 64), fileByteCount: 1, format: .epub)
        let locator = Locator(
            bookFingerprint: fingerprint, href: "a.xhtml", progression: 0.1, totalProgression: 0.1,
            cfi: nil, page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: "q", textContextBefore: nil, textContextAfter: nil)
        let own = HighlightRecord(
            highlightId: rootId, locator: locator, anchor: nil, profileKey: "k", selectedText: "q",
            color: "yellow", note: "mine", createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 1), replyTo: nil)
        let items = AnnotationThreads.items(own: [own], teammates: displays, me: me)
        let thread = AnnotationThreads.thread(containing: .teammate("r"), in: items)
        #expect(thread?.root?.source == .own(rootId))
        #expect(thread?.replies.map(\.id) == ["r"])
    }

    @Test func cachedTeamRowIsMe() {
        let row = TeamMember(id: "x", initial: "Q", colorSlot: 3)
        #expect(UpdateConversationTeam.me(cached: row, accountId: "y", accountName: "z") == row)
        #expect(UpdateConversationTeam.me(cached: nil, accountId: nil, accountName: "z") == nil)
    }

    @Test func timeLabelSaysTodayAndYesterday() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let time = now.formatted(date: .omitted, time: .shortened)
        #expect(AnnotationThreadView.timeLabel(now, now: now) == "Today \(time)")
        let yesterday = now.addingTimeInterval(-86_400)
        #expect(AnnotationThreadView.timeLabel(yesterday, now: now).hasPrefix("Yesterday "))
    }
}
