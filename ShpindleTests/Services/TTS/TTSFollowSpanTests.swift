// Purpose: Task 0133 — the spoken sentence as the page script looks for it
// (`TTSFollowSpan`), the follow-along's move rule (`ReadAloudFollowStep`), and
// 0132's three P2s: CJK word snap, repeated passages, never moving backwards.
//
// @coordinates-with: TTSFollowSpan.swift, ReadiumReaderCoordinator+ReadAloudFollow.swift,
//   TTSStartOffset.swift

#if canImport(UIKit)
import Testing
import Foundation
import ReadiumShared
@testable import Shpindle

@Suite("TTS follow span and step (task 0133)")
struct TTSFollowSpanTests {

    private func span(_ text: String, at offset: Int, section: NSRange? = nil) throws -> TTSFollowSpan {
        let ns = text as NSString
        let compact = TTSCompactText(text: ns, section: section ?? NSRange(location: 0, length: ns.length))
        return try #require(TTSFollowSpan.make(in: ns, compact: compact, at: offset))
    }

    // MARK: - Span

    @Test func span_isTheSentenceAroundTheSpokenWord_withoutWhitespace() throws {
        let text = "First one here. The keeper counts  the tide. Last."
        let at = (text as NSString).range(of: "counts").location
        let s = try span(text, at: at + 2)
        #expect(s.sentenceStart == (text as NSString).range(of: "The keeper").location)
        #expect(s.quote == "Thekeepercountsthetide.")
        #expect(s.length == "Thekeepercountsthetide.".count)
        // The spoken word starts after "Thekeeper" (9 kept units).
        #expect(s.word == 9)
        #expect(s.wordLength == "counts".count)
        #expect(s.wordQuote.hasPrefix("countsthetide."))
        #expect(s.ordinal == 0 && s.total == 1)
    }

    /// 0132 item 2: a repeated passage. The spoken one is the third: the page
    /// script takes the third occurrence too, not the first good match.
    @Test func span_repeatedPassage_countsTheOccurrencesBeforeIt() throws {
        let line = "The keeper counts the tide. "
        let text = String(repeating: line, count: 5)
        let third = (line as NSString).length * 2
        let s = try span(text, at: third + 4)
        #expect(s.sentenceStart == third)
        #expect(s.ordinal == 2)
        #expect(s.total == 5)
        #expect(abs(s.share - 0.4) < 0.01)
    }

    @Test func span_staysInItsChapter() throws {
        let text = "Chapter one ends here.\n\nChapter two starts here."
        let two = (text as NSString).range(of: "Chapter two").location
        let section = NSRange(location: two, length: (text as NSString).length - two)
        let s = try span(text, at: two + 3, section: section)
        #expect(s.quote.hasPrefix("Chaptertwo"))
        #expect(s.ordinal == 0)
        let ns = text as NSString
        let compact = TTSCompactText(text: ns, section: section)
        #expect(TTSFollowSpan.make(in: ns, compact: compact, at: 2) == nil)
    }

    /// Review r1: only the underline is capped. The spoken word keeps its real
    /// place in a long sentence, and the underline window holds it.
    @Test func span_longSentence_capsTheUnderline_notTheSpokenWord() throws {
        let text = String(repeating: "word ", count: 400) + "end."
        let s = try span(text, at: 1500)
        #expect(s.word == 1200)  // 300 words of 4 kept units before it
        #expect(s.wordQuote.hasPrefix("wordword"))
        #expect(s.length == TTSFollowSpan.maxLength)
        #expect(s.underlineFrom <= s.word && s.word < s.underlineFrom + s.length)
        #expect(s.underlineFrom + s.length <= 1604)  // inside the sentence
        // A short sentence is underlined whole.
        let short = try span("Short one. Next.", at: 2)
        #expect(short.underlineFrom == 0)
    }

    /// 0132 item 1: CJK has no spaces. The spoken character starts the word,
    /// not the paragraph's first character.
    @Test func cjk_wordStart_snapsToTheCharacter_notTheParagraph() throws {
        let paragraph = String(repeating: "灯台守は潮の満ち引きを数える", count: 10)
        let text = "前の段落。" + "\n" + paragraph
        let ns = text as NSString
        let at = ns.length - 20
        let start = TTSStartOffset.wordStart(in: ns, at: at, floor: 0)
        #expect(start <= at && start > at - 6, "snapped to \(start), spoken \(at)")
        let quote = try #require(TTSStartOffset.spokenQuote(
            in: text, at: at, within: NSRange(location: 0, length: ns.length)))
        #expect(quote.highlight.hasPrefix(ns.substring(with: NSRange(location: start, length: 4))))
        #expect(quote.before.count > 20)
        // Latin text still snaps back to the word start.
        let latin = "The keeper counts" as NSString
        #expect(TTSStartOffset.wordStart(in: latin, at: 13, floor: 0) == 11)
    }

    @Test func cjk_span_placesTheSpokenCharacter() throws {
        let text = "灯台守は潮を数える。灯台守は星を数える。"
        let ns = text as NSString
        let at = ns.range(of: "星").location
        let s = try span(text, at: at)
        #expect(s.sentenceStart == ns.range(of: "灯台守は星").location)
        #expect(s.quote == "灯台守は星を数える。")
        #expect(s.word == 4)
    }

    @Test func wordStart_neverSplitsACharacter() {
        let text = "ab 😀😀 cd" as NSString
        // Index 4 is the low half of the first emoji.
        #expect(TTSStartOffset.wordStart(in: text, at: 4, floor: 0) == 3)
    }

    // MARK: - Step

    private func placement(
        _ position: ReadAloudPlacement.Position, pages: Int = 0, atEnd: Bool = false
    ) -> ReadAloudPlacement {
        ReadAloudPlacement(position: position, pages: pages, atEnd: atEnd, sentence: nil, word: nil)
    }

    /// The main 0133 bug: starting on a page that shows the spoken words never navigates.
    @Test func step_spokenWordOnThePage_stays() {
        #expect(ReadAloudFollowStep.decide(spoken: 3, shown: 3, placement: placement(.visible)) == .stay)
    }

    @Test func step_nextPage_turnsForward_furtherAhead_jumps() {
        #expect(ReadAloudFollowStep.decide(spoken: 3, shown: 3, placement: placement(.after, pages: 1)) == .turnForward)
        let word = ReadAloudPlacement.Quote(selector: "#p", highlight: "keeper", before: "The ", after: " counts", unique: true)
        let ahead = ReadAloudPlacement(position: .after, pages: 4, atEnd: false, sentence: nil, word: word)
        #expect(ReadAloudFollowStep.decide(spoken: 3, shown: 3, placement: ahead) == .jump)
        // Review r2: with no usable word locator, one page at a time.
        #expect(ReadAloudFollowStep.decide(spoken: 3, shown: 3, placement: placement(.after, pages: 4)) == .turnForward)
    }

    /// 0132 item 3: whatever the layout (image pages), never backwards.
    @Test func step_neverMovesBackwards() {
        #expect(ReadAloudFollowStep.decide(spoken: 3, shown: 3, placement: placement(.before, pages: -2)) == .stay)
        #expect(ReadAloudFollowStep.decide(spoken: 2, shown: 3, placement: placement(.after, pages: 1)) == .stay)
    }

    @Test func step_unplaced_stays() {
        #expect(ReadAloudFollowStep.decide(spoken: 3, shown: 3, placement: placement(.unknown)) == .stay)
        #expect(ReadAloudFollowStep.decide(spoken: 3, shown: 3, placement: nil) == .stay)
        #expect(ReadAloudFollowStep.decide(spoken: nil, shown: 3, placement: placement(.after, pages: 1)) == .stay)
        // Review r3: a shown chapter that can't be placed is caught up from.
        #expect(ReadAloudFollowStep.decide(spoken: 3, shown: nil, placement: placement(.after, pages: 1)) == .jump)
    }

    @Test func step_nextChapter_turnsOnlyFromTheLastPage() {
        #expect(ReadAloudFollowStep.decide(spoken: 4, shown: 3, placement: placement(.unknown, atEnd: true)) == .turnForward)
        #expect(ReadAloudFollowStep.decide(spoken: 4, shown: 3, placement: placement(.unknown, atEnd: false)) == .jump)
        #expect(ReadAloudFollowStep.decide(spoken: 6, shown: 3, placement: placement(.unknown, atEnd: true)) == .jump)
    }

    @Test func placementReply_isParsed() throws {
        let json = #"""
        {"position":"after","pages":1,"atEnd":false,
         "sentence":{"selector":"body > p:nth-child(3)","highlight":"The keeper.","before":"x","after":"y"},
         "word":null}
        """#
        let parsed = try #require(ReadAloudPlacement.parse(json))
        #expect(parsed.position == .after)
        #expect(parsed.pages == 1)
        #expect(parsed.sentence?.selector == "body > p:nth-child(3)")
        #expect(parsed.word == nil)
        #expect(ReadAloudPlacement.parse("null") == nil)
    }

    @Test func readAloudLocator_carriesTheElementAndExactText() throws {
        let chapter = try #require(ReadiumShared.Locator(
            href: try #require(RelativeURL(path: "OEBPS/chapter1.xhtml")), mediaType: .xhtml,
            locations: .init(progression: 0.5)))
        let quote = ReadAloudPlacement.Quote(selector: "#p3", highlight: "keeper", before: "The ", after: " counts")
        let locator = ReadiumReaderCoordinator.readAloudLocator(quote, in: chapter)
        #expect(locator.href == chapter.href)
        #expect(locator.locations.otherLocations["cssSelector"] == .string("#p3"))
        #expect(locator.locations.progression == nil)
        #expect(locator.text.highlight == "keeper")
        #expect(locator.text.before == "The ")
    }

    // MARK: - Service

    @Test @MainActor func service_followSpan_usesTheTextBeingRead() throws {
        let service = TTSService(synthesizerFactory: { MockSpeechSynthesizer() })
        let text = "One sentence here. Another sentence there."
        service.startReading(text: text, fromOffset: 19)
        let s = try #require(service.followSpan(at: 20, within: NSRange(location: 0, length: (text as NSString).length)))
        #expect(s.sentenceStart == 19)
        service.stop()
        #expect(service.followSpan(at: 20, within: NSRange(location: 0, length: 10)) == nil)
    }
}
#endif
