// Purpose: Task 0126 — where read-aloud starts in the whole-book text.
// Read aloud used `currentLocator.charOffsetUTF16 ?? 0`, but EPUB locators never
// carry a UTF-16 offset, so it always spoke from the start of the book, and the
// follow-along then moved the reader to page 1. This maps a reader position
// (spine href + progression, optionally the text found there) onto an offset into
// the text `ReaderTTSTextLoader` returns.
//
// Key decisions:
// - The spine sections come from the same strip + trim + "\n\n" join the TTS text
//   uses (`ReadiumTTSFollowMapper.buildEntries`), so href → span is exact.
// - Progression gives an estimate (start + fraction × length). A quote (the
//   selection, or the first visible text) is then looked for inside that spine,
//   whitespace-tolerant, and the match nearest the estimate wins; the text before
//   it breaks ties between repeated phrases.
// - Without a quote the estimate snaps back to the start of its word, never into
//   the previous spine.
// - Bounded work: the quote is cut to its first words, and only one spine is
//   searched.
//
// @coordinates-with: ReaderTTSTextLoader.swift, ReadiumTTSFollowMapper.swift,
//   ReaderContainerView+Sheets.swift

import Foundation

/// The text read aloud for a book, with each EPUB spine's span inside it.
struct TTSBookText: Sendable, Equatable {
    let text: String
    /// Non-empty spine documents in reading order (EPUB only; empty otherwise).
    let sections: [ReadiumTTSFollowMapper.Entry]
}

/// Where in a spine document read-aloud should begin.
struct TTSStartAnchor: Sendable, Equatable {
    /// OPF-relative spine href (the form `EPUBParser` and `currentLocator` use).
    let href: String
    /// 0...1 position inside the spine document, if known.
    let progression: Double?
    /// Text at the position (a selection, or the first visible text).
    let quote: String?
    /// Text just before `quote`, used to pick between repeated phrases.
    let quoteBefore: String?

    init(href: String, progression: Double?, quote: String? = nil, quoteBefore: String? = nil) {
        self.href = href
        self.progression = progression
        self.quote = quote
        self.quoteBefore = quoteBefore
    }
}

enum TTSStartOffset {
    /// Words of the quote searched for. Enough to be unique in practice while
    /// keeping the pattern small.
    static let quoteWordLimit = 12
    /// Words of the before-context compared when a quote occurs more than once.
    static let contextWordLimit = 6

    /// UTF-16 offset into `book.text` where reading `anchor` should begin, or nil
    /// when the anchor's href is not a spine document with text.
    static func offset(for anchor: TTSStartAnchor, in book: TTSBookText) -> Int? {
        guard let section = book.sections.first(where: { $0.href == anchor.href }) else {
            return nil
        }
        let ns = book.text as NSString
        // Defensive: a section table that does not fit the text is ignored.
        guard section.start >= 0, section.length > 0,
              section.start + section.length <= ns.length else { return nil }
        let fraction = anchor.progression.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil } ?? 0
        let estimate = section.start + Int((Double(section.length) * fraction).rounded(.down))
        let sectionRange = NSRange(location: section.start, length: section.length)
        if let quote = anchor.quote,
           let match = quoteMatch(quote, before: anchor.quoteBefore, in: ns,
                                  range: sectionRange, near: estimate) {
            return match
        }
        return wordStart(in: ns, at: min(estimate, section.start + section.length - 1),
                         floor: section.start)
    }

    // MARK: - Quote search

    private static func quoteMatch(
        _ quote: String, before: String?, in ns: NSString, range: NSRange, near estimate: Int
    ) -> Int? {
        let words = Self.words(quote).prefix(quoteWordLimit)
        guard !words.isEmpty,
              let regex = try? NSRegularExpression(pattern: pattern(for: Array(words)))
        else { return nil }
        let starts = regex.matches(in: ns as String, range: range).map(\.range.location)
        guard !starts.isEmpty else { return nil }
        let context = before.map { Array(Self.words($0).suffix(contextWordLimit)) } ?? []
        let withContext = context.isEmpty ? [] : starts.filter {
            precededBy(context, at: $0, in: ns, floor: range.location)
        }
        let candidates = withContext.isEmpty ? starts : withContext
        return candidates.min { abs($0 - estimate) < abs($1 - estimate) }
    }

    /// Whether the words just before `location` end with `context`.
    private static func precededBy(_ context: [String], at location: Int, in ns: NSString, floor: Int) -> Bool {
        let span = min(location - floor, 400)
        guard span > 0 else { return false }
        let preceding = ns.substring(with: NSRange(location: location - span, length: span))
        let tail = Array(words(preceding).suffix(context.count))
        return tail == context
    }

    private static func words(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).map(String.init)
    }

    /// The words in order, any run of whitespace between them.
    private static func pattern(for words: [String]) -> String {
        words.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "\\s+")
    }

    // MARK: - Word snap

    /// UTF-16 units of context on each side when finding a word's start.
    static let wordScanLimit = 32

    /// Start of the word holding `location`, never before `floor`; the
    /// location's own character when it is between words. Task 0133 (0132
    /// item 1): system word breaking, so text without spaces (CJK) snaps to its
    /// word, not back to the start of the paragraph.
    static func wordStart(in ns: NSString, at location: Int, floor: Int) -> Int {
        let start = max(location, floor)
        guard start < ns.length else { return start }
        // A whole character: off a low surrogate or a combining mark.
        let character = max(floor, ns.rangeOfComposedCharacterSequence(at: start).location)
        let low = max(floor, character - wordScanLimit)
        let high = min(ns.length, character + wordScanLimit)
        var result = character
        ns.enumerateSubstrings(
            in: NSRange(location: low, length: high - low), options: [.byWords, .substringNotRequired]
        ) { _, range, _, stop in
            if range.location <= character, character < range.location + range.length {
                result = range.location
                stop.pointee = true
            } else if range.location > character {
                stop.pointee = true
            }
        }
        return result
    }
}

/// Task 0126 review r2: the spoken text around an offset, as a text quote the
/// navigator can place in the rendered page (Readium matches it fuzzily, with
/// the text before and after as context). A text-length fraction is not a
/// layout progression, so the follow-along navigates by this quote.
struct TTSSpokenQuote: Sendable, Equatable {
    let highlight: String
    let before: String
    let after: String
}

extension TTSStartOffset {
    /// UTF-16 units of quote, and of context on each side.
    static let spokenQuoteLength = 48

    /// The quote starting at `offset` (a spoken word's start), kept inside
    /// `section` (its spine's span), from the start of its word and on whole
    /// characters. Nil when `offset` is
    /// outside the section or only whitespace follows it.
    static func spokenQuote(in text: String, at offset: Int, within section: NSRange) -> TTSSpokenQuote? {
        let ns = text as NSString
        let low = section.location, high = section.location + section.length
        guard section.length > 0, offset >= low, offset < high, high <= ns.length else { return nil }
        // From the start of the word (voices report word starts; not all do).
        let offset = wordStart(in: ns, at: offset, floor: low)
        // End on a word boundary, at most twice the length.
        var end = min(high, offset + spokenQuoteLength)
        while end < high, end - offset < spokenQuoteLength * 2,
              let scalar = Unicode.Scalar(ns.character(at: end)),
              !CharacterSet.whitespacesAndNewlines.contains(scalar) { end += 1 }
        func piece(_ from: Int, _ to: Int) -> String {
            guard to > from else { return "" }
            return ns.substring(with: ns.rangeOfComposedCharacterSequences(
                for: NSRange(location: from, length: to - from)))
        }
        let highlight = piece(offset, end)
        guard !highlight.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return TTSSpokenQuote(
            highlight: highlight,
            before: piece(max(low, offset - spokenQuoteLength), offset),
            after: piece(end, min(high, end + spokenQuoteLength)))
    }
}
