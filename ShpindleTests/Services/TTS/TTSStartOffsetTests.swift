// Purpose: Task 0126 — read aloud started at the beginning of the book. These pin
// where it starts: the page on screen (spine href + progression, refined by the
// first visible text) or a selection, and that the chunks spoken from there begin
// at that offset, including a selection that spans a chunk boundary.
//
// @coordinates-with: Shpindle/Services/TTS/TTSStartOffset.swift,
//   Shpindle/Services/TTS/ReaderTTSTextLoader.swift, TTSChunker.swift

import Testing
import Foundation
@testable import Shpindle

@Suite("TTSStartOffset (task 0126)")
@MainActor
struct TTSStartOffsetTests {

    /// Three spines; ch2 is long enough for several TTS chunks.
    private static func paragraphs(_ prefix: String, _ count: Int) -> String {
        (1...count).map { "\(prefix) paragraph \($0). The keeper counts the tide and writes it down." }
            .joined(separator: "\n")
    }

    private static let book: TTSBookText = {
        let book = ReaderTTSTextLoader.book(fromSpineTexts: [
            (href: "OEBPS/ch1.xhtml", text: "  " + paragraphs("One", 20) + "\n"),
            (href: "OEBPS/empty.xhtml", text: "   "),
            (href: "OEBPS/ch2.xhtml", text: paragraphs("Two", 200)),
            (href: "OEBPS/ch3.xhtml", text: paragraphs("Three", 5)),
        ])
        return book!
    }()

    private func section(_ href: String) throws -> ReadiumTTSFollowMapper.Entry {
        try #require(Self.book.sections.first { $0.href == href })
    }

    private func text(at offset: Int, length: Int) -> String {
        (Self.book.text as NSString).substring(with: NSRange(location: offset, length: length))
    }

    // MARK: - Book text

    @Test func bookText_sectionsLineUpWithTheSpokenText() throws {
        let ch2 = try section("OEBPS/ch2.xhtml")
        #expect(text(at: ch2.start, length: 18) == "Two paragraph 1. T")
        let ch3 = try section("OEBPS/ch3.xhtml")
        #expect(text(at: ch3.start, length: 6) == "Three ")
        #expect(Self.book.sections.map(\.href) == ["OEBPS/ch1.xhtml", "OEBPS/ch2.xhtml", "OEBPS/ch3.xhtml"])
    }

    // MARK: - Page on screen

    /// The bug: an EPUB position has no UTF-16 offset, so reading started at 0.
    @Test func midChapterPosition_startsInsideThatChapter_notAtZero() throws {
        let ch2 = try section("OEBPS/ch2.xhtml")
        let anchor = TTSStartAnchor(href: "OEBPS/ch2.xhtml", progression: 0.5)
        let offset = try #require(TTSStartOffset.offset(for: anchor, in: Self.book))
        #expect(offset > ch2.start + ch2.length / 2 - 30)
        #expect(offset <= ch2.start + ch2.length / 2)
        // Snapped to a word start.
        let before = text(at: offset - 1, length: 1)
        #expect(before == " " || before == "\n")
    }

    @Test func firstVisibleText_pinsTheStartToThatParagraph() throws {
        let anchor = TTSStartAnchor(
            href: "OEBPS/ch2.xhtml", progression: 0.31,
            quote: "Two paragraph 64.  The keeper\n counts the tide")
        let offset = try #require(TTSStartOffset.offset(for: anchor, in: Self.book))
        #expect(text(at: offset, length: 17) == "Two paragraph 64.")
    }

    @Test func repeatedQuote_takesTheOccurrenceNearestThePosition() throws {
        let ch2 = try section("OEBPS/ch2.xhtml")
        let anchor = TTSStartAnchor(
            href: "OEBPS/ch2.xhtml", progression: 0.75, quote: "The keeper counts the tide")
        let offset = try #require(TTSStartOffset.offset(for: anchor, in: Self.book))
        let estimate = ch2.start + Int(Double(ch2.length) * 0.75)
        // One paragraph is ~60 units; the nearest match is within one of them.
        #expect(abs(offset - estimate) < 70)
        #expect(text(at: offset, length: 10) == "The keeper")
    }

    @Test func repeatedQuote_contextBeforePicksTheRightOne() throws {
        let anchor = TTSStartAnchor(
            href: "OEBPS/ch2.xhtml", progression: 0.9,
            quote: "The keeper counts the tide", quoteBefore: "Two paragraph 12.")
        let offset = try #require(TTSStartOffset.offset(for: anchor, in: Self.book))
        #expect(text(at: offset - 18, length: 28) == "Two paragraph 12. The keeper")
    }

    @Test func quoteNotFound_fallsBackToProgression() throws {
        let ch3 = try section("OEBPS/ch3.xhtml")
        let anchor = TTSStartAnchor(href: "OEBPS/ch3.xhtml", progression: 0, quote: "Not in this book")
        #expect(TTSStartOffset.offset(for: anchor, in: Self.book) == ch3.start)
    }

    @Test func quoteIsOnlySearchedInItsOwnChapter() throws {
        let ch3 = try section("OEBPS/ch3.xhtml")
        // "One paragraph 3." exists, but in ch1.
        let anchor = TTSStartAnchor(href: "OEBPS/ch3.xhtml", progression: 0, quote: "One paragraph 3.")
        #expect(TTSStartOffset.offset(for: anchor, in: Self.book) == ch3.start)
    }

    @Test func unknownHref_isNil() {
        #expect(TTSStartOffset.offset(
            for: TTSStartAnchor(href: "OEBPS/empty.xhtml", progression: 0.5), in: Self.book) == nil)
        #expect(TTSStartOffset.offset(
            for: TTSStartAnchor(href: "nope.xhtml", progression: 0.5), in: Self.book) == nil)
    }

    @Test func badProgression_isClampedIntoTheChapter() throws {
        let ch1 = try section("OEBPS/ch1.xhtml")
        for p in [-3.0, .nan, .infinity, 7.0] {
            let offset = try #require(TTSStartOffset.offset(
                for: TTSStartAnchor(href: "OEBPS/ch1.xhtml", progression: p), in: Self.book))
            #expect(offset >= ch1.start && offset < ch1.start + ch1.length)
        }
    }

    // MARK: - A paragraph that spans pages (round 1 P2)

    /// One long paragraph that runs over several pages: the page starts in the
    /// middle of it, at "sentence 41".
    private static let longParagraph: TTSBookText = {
        let sentences = (1...80).map { "This is sentence \($0) of the long paragraph." }
        return ReaderTTSTextLoader.book(fromSpineTexts: [
            (href: "OEBPS/intro.xhtml", text: "A short intro."),
            (href: "OEBPS/long.xhtml", text: "<Heading>\n" + sentences.joined(separator: " ")),
        ])!
    }()

    /// The page's first word (measured on the page) is mid-paragraph: reading starts
    /// there, not at the paragraph's first word on the previous page.
    @Test func pageStartingMidParagraph_startsAtTheFirstWordOnThePage() throws {
        let anchor = TTSStartAnchor(
            href: "OEBPS/long.xhtml", progression: 0.45,
            quote: "sentence 41 of the long paragraph. This is sentence 42 of",
            quoteBefore: "<Heading>\nThis is sentence 39 of the long paragraph. This is sentence 40 of the long paragraph. This is ")
        let offset = try #require(TTSStartOffset.offset(for: anchor, in: Self.longParagraph))
        let ns = Self.longParagraph.text as NSString
        #expect(ns.substring(with: NSRange(location: offset, length: 11)) == "sentence 41")
    }

    /// Readium's element text (the whole paragraph) is the fallback: it starts
    /// at the paragraph, which is what the measured first word improves on.
    @Test func elementTextFallback_startsAtTheParagraph() throws {
        let anchor = TTSStartAnchor(
            href: "OEBPS/long.xhtml", progression: 0.45,
            quote: "This is sentence 1 of the long paragraph. This is sentence 2")
        let offset = try #require(TTSStartOffset.offset(for: anchor, in: Self.longParagraph))
        let ns = Self.longParagraph.text as NSString
        #expect(ns.substring(with: NSRange(location: offset, length: 18)) == "This is sentence 1")
    }

    @Test func firstVisibleTextReply_isParsedAndBounded() throws {
        let long = String(repeating: "word ", count: 200)
        let json = #"{"text":"\#(long)","before":"tail of the previous page "}"#
        let visible = try #require(ReadiumReaderCoordinator.parseFirstVisibleText(json))
        #expect(visible.source == .page)
        #expect(visible.text.count == ReadiumReaderCoordinator.readAloudQuoteLength)
        #expect(visible.before == "tail of the previous page ")
        #expect(ReadiumReaderCoordinator.parseFirstVisibleText(#"{"text":"   "}"#) == nil)
        #expect(ReadiumReaderCoordinator.parseFirstVisibleText("null") == nil)
    }

    // MARK: - Spoken quote for the follow-along (review r2)

    @Test func spokenQuote_startsAtTheWord_andStaysInItsChapter() throws {
        let ch2 = try section("OEBPS/ch2.xhtml")
        let range = NSRange(location: ch2.start, length: ch2.length)
        // Mid-word ("keeper"): the quote starts at the word.
        let word = (Self.book.text as NSString).range(of: "keeper", range: range).location
        let quote = try #require(TTSStartOffset.spokenQuote(in: Self.book.text, at: word + 3, within: range))
        #expect(quote.highlight.hasPrefix("keeper counts the tide"))
        #expect(quote.before.hasSuffix("Two paragraph 1. The "))
        #expect(!quote.highlight.hasSuffix(" "))
        // At the chapter start, no text from the chapter before.
        let first = try #require(TTSStartOffset.spokenQuote(in: Self.book.text, at: ch2.start, within: range))
        #expect(first.before.isEmpty)
        #expect(first.highlight.hasPrefix("Two paragraph 1."))
    }

    @Test func spokenQuote_outsideTheSection_isNil() throws {
        let ch2 = try section("OEBPS/ch2.xhtml")
        let range = NSRange(location: ch2.start, length: ch2.length)
        #expect(TTSStartOffset.spokenQuote(in: Self.book.text, at: ch2.start - 1, within: range) == nil)
        #expect(TTSStartOffset.spokenQuote(in: Self.book.text, at: ch2.start + ch2.length, within: range) == nil)
    }

    @Test func spokenQuote_keepsWholeCharacters() throws {
        let text = String(repeating: "😀", count: 40) + " tail"
        let quote = try #require(TTSStartOffset.spokenQuote(
            in: text, at: 0, within: NSRange(location: 0, length: (text as NSString).length)))
        #expect(quote.highlight.unicodeScalars.allSatisfy { $0.properties.isEmoji || $0 == " " })
        #expect((quote.highlight as NSString).length % 2 == 0)
    }

    // MARK: - DEBUG page checks

    @Test func pageCheck_firstWordsAndContains() {
        let visible = ["Line", "041.", "The", "keeper", "counts", "tide", "041", "and", "writes"]
        #expect(ReadAloudPageCheck.startsWith(visible, "Line 041. The keeper counts tide"))
        #expect(!ReadAloudPageCheck.startsWith(visible, "The keeper counts tide 041 and"))
        #expect(ReadAloudPageCheck.contains(visible, "The keeper counts tide 041 and writes"))
        // Same opening words, another line: not on this page.
        #expect(!ReadAloudPageCheck.contains(visible, "The keeper counts tide 042 and"))
        #expect(!ReadAloudPageCheck.contains([], "x"))
    }

    // MARK: - Chunks spoken from the start

    /// Mid-chapter start: the first utterance begins exactly at the start offset.
    @Test func chunksFromMidChapterStart_beginAtTheStartOffset() throws {
        let mock = MockSpeechSynthesizer()
        let service = TTSService(
            preferences: .ephemeral(), previewSynthesizerFactory: { MockSpeechSynthesizer() },
            synthesizerFactory: { mock })
        let offset = try #require(TTSStartOffset.offset(
            for: TTSStartAnchor(href: "OEBPS/ch2.xhtml", progression: 0.4), in: Self.book))
        service.startReading(text: Self.book.text, fromOffset: offset)
        let spoken = try #require(mock.spokenUtterances.last?.speechString)
        #expect(spoken.hasPrefix(text(at: offset, length: 40)))
        #expect(service.currentOffsetUTF16 == offset)
    }

    /// A selection that spans a chunk boundary: reading starts at the selection,
    /// and the next chunk continues exactly where the first one ended.
    @Test func selectionAcrossChunkBoundary_startsAtSelectionAndContinues() throws {
        let ch2 = try section("OEBPS/ch2.xhtml")
        let ns = Self.book.text as NSString
        // The first chunk from the chapter start ends near maxChunkLength; pick a
        // selection that straddles that end.
        let boundary = TTSChunker.chunkEnd(in: ns, from: ch2.start)
        let selStart = TTSStartOffset.offset(
            for: TTSStartAnchor(href: "OEBPS/ch2.xhtml",
                                progression: Double(boundary - 40 - ch2.start) / Double(ch2.length)),
            in: Self.book)!
        let selected = text(at: selStart, length: 80)
        #expect(selStart < boundary && selStart + 80 > boundary)
        let before = text(at: selStart - 20, length: 20)
        let anchor = TTSStartAnchor(
            href: "OEBPS/ch2.xhtml",
            progression: Double(selStart - ch2.start) / Double(ch2.length),
            quote: selected, quoteBefore: before)
        let offset = try #require(TTSStartOffset.offset(for: anchor, in: Self.book))
        #expect(offset == selStart)

        let mock = MockSpeechSynthesizer()
        let service = TTSService(
            preferences: .ephemeral(), previewSynthesizerFactory: { MockSpeechSynthesizer() },
            synthesizerFactory: { mock })
        service.startReading(text: Self.book.text, fromOffset: offset)
        let first = try #require(mock.spokenUtterances.last?.speechString)
        #expect(first.hasPrefix(selected.prefix(40)))
        let firstEnd = offset + (first as NSString).length
        service.handleChunkFinished()
        let second = try #require(mock.spokenUtterances.last?.speechString)
        #expect(second.hasPrefix(text(at: firstEnd, length: 20)))
        #expect(firstEnd + (second as NSString).length <= ns.length)
    }

    @Test func startReading_bumpsTheSessionRevision_butSkipsDoNot() {
        let mock = MockSpeechSynthesizer()
        let service = TTSService(
            preferences: .ephemeral(), previewSynthesizerFactory: { MockSpeechSynthesizer() },
            synthesizerFactory: { mock })
        service.startReading(text: Self.book.text, fromOffset: 100)
        #expect(service.readingStartRevision == 1)
        #expect(service.readingStartOffset == 100)
        service.skipSentence(forward: true)
        #expect(service.readingStartRevision == 1)
        service.startReading(text: Self.book.text, fromOffset: 500)
        #expect(service.readingStartRevision == 2)
        #expect(service.readingStartOffset == 500)
    }
}
