// Purpose: Task 0133 — the spoken sentence, described so the page can find it.
// The follow-along underlines the sentence being spoken and turns the page only
// when the spoken word has left the page. Both need the spoken words placed in
// the rendered chapter, and Readium's own quote matching picks the first good
// match, which in a repeated passage is the wrong one (0132 item 2).
//
// Key decisions:
// - Matching ignores whitespace: the spoken text is `stripHTML` output (blocks
//   joined by spaces, runs collapsed) and the page's text nodes are not, and
//   CJK text has no spaces to snap to (0132 item 1).
// - Which occurrence: the spoken sentence is the n-th occurrence of its first
//   characters in its chapter's text. The page takes the n-th occurrence too
//   when its count agrees, else the one nearest the same share of the chapter.
// - The sentence comes from a bounded window around the spoken offset; long
//   sentences are capped. All work is bounded by the chapter's length.
//
// @coordinates-with: TTSService.swift, ReadiumReaderCoordinator+ReadAloudFollow.swift,
//   ReadiumEPUBHost+TTSFollow.swift

import Foundation

/// Whitespace as both the spoken text and the page script see it. The page
/// script (`ReadiumReaderCoordinator.readAloudLocateScript`) uses the same list.
enum TTSFollowWhitespace {
    static func contains(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x09...0x0D, 0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200B,
             0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF:
            return true
        default:
            return false
        }
    }
}

/// A chapter's spoken text without whitespace, and where each kept unit came from.
struct TTSCompactText: Sendable, Equatable {
    /// The section it was built from (UTF-16, whole spoken text).
    let section: NSRange
    /// The kept UTF-16 units, as a string.
    let text: String
    /// For each kept unit, its offset in the whole spoken text.
    let offsets: [Int]

    init(text whole: NSString, section: NSRange) {
        self.section = section
        var units: [UInt16] = []
        var offsets: [Int] = []
        units.reserveCapacity(section.length)
        offsets.reserveCapacity(section.length)
        for i in section.location..<(section.location + section.length) {
            let unit = whole.character(at: i)
            guard !TTSFollowWhitespace.contains(unit) else { continue }
            units.append(unit)
            offsets.append(i)
        }
        self.text = String(utf16CodeUnits: units, count: units.count)
        self.offsets = offsets
    }

    var count: Int { offsets.count }

    /// Index of the first kept unit at or after `offset`.
    func index(atOrAfter offset: Int) -> Int {
        var lo = 0, hi = offsets.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if offsets[mid] < offset { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}

/// The sentence being spoken, for the page script to place.
struct TTSFollowSpan: Sendable, Equatable, Codable {
    /// UTF-16 start of the sentence in the whole spoken text (identifies it).
    let sentenceStart: Int
    /// The sentence's first characters, whitespace removed.
    let quote: String
    /// Occurrences of `quote` in the chapter before this one, and in all.
    let ordinal: Int
    let total: Int
    /// The sentence's start as a share (0...1) of the chapter's kept units.
    let share: Double
    /// The underlined part of the sentence: from this many kept units after
    /// its start, this many kept units (the whole sentence unless it is long).
    let underlineFrom: Int
    let length: Int
    /// The spoken word: its first kept unit, counted from the sentence start,
    /// and its kept length.
    let word: Int
    let wordLength: Int
    /// The spoken word's first characters (whitespace removed), and its share,
    /// to place the word when the sentence's start can't be found.
    let wordQuote: String
    let wordShare: Double

    /// What the underline shows: the sentence and the window of it. A new key
    /// redraws the underline (review r2: a long sentence's window moves).
    var underlineKey: String { "\(sentenceStart):\(underlineFrom)" }

    /// Kept units of the sentence used to find it.
    static let quoteLength = 32
    /// Kept units of the word used to find it on its own.
    static let wordQuoteLength = 24
    /// Most kept units taken as the spoken word (CJK runs have no spaces).
    static let maxWordLength = 24
    /// Most kept units of a sentence underlined.
    static let maxLength = 600
    /// UTF-16 units searched for sentence bounds on either side of the offset.
    static let window = 2000
    /// Most occurrences counted; past it the share decides.
    static let maxOccurrences = 2000

    /// The sentence holding `offset` in `whole`, inside `compact`'s section.
    /// Nil when the offset is outside the section or no text is around it.
    static func make(in whole: NSString, compact: TTSCompactText, at offset: Int) -> TTSFollowSpan? {
        let section = compact.section
        let end = section.location + section.length
        guard compact.count > 0, offset >= section.location, offset < end, end <= whole.length else {
            return nil
        }
        let sentence = sentenceRange(in: whole, at: offset, within: section)
        let first = compact.index(atOrAfter: sentence.location)
        let last = compact.index(atOrAfter: sentence.location + sentence.length)
        guard first < compact.count, last > first else { return nil }
        // The real spoken word, wherever it is in the sentence (review r1: a
        // capped sentence must not move it back).
        let wordIndex = min(max(compact.index(atOrAfter: TTSStartOffset.wordStart(
            in: whole, at: offset, floor: section.location)), first), last - 1)
        // Only the underline is capped: a window of the sentence holding the
        // word, moved in half-window steps (so it is redrawn every 300 units,
        // not every word), always with half a window still ahead of the word.
        let length = min(last - first, maxLength)
        let step = maxLength / 2
        let underlineFrom = min((wordIndex - first) / step * step, last - first - length)
        var wordEnd = wordIndex
        while wordEnd < compact.count, wordEnd < last, wordEnd - wordIndex < maxWordLength,
              compact.offsets[wordEnd] - compact.offsets[wordIndex] == wordEnd - wordIndex {
            wordEnd += 1
        }
        let units = compact.text as NSString
        let quote = units.substring(with: NSRange(location: first, length: min(quoteLength, last - first)))
        let wordQuote = units.substring(with: NSRange(
            location: wordIndex, length: min(wordQuoteLength, compact.count - wordIndex)))
        let (ordinal, total) = occurrences(of: quote, in: units, before: first)
        let total1 = Double(max(compact.count, 1))
        return TTSFollowSpan(
            sentenceStart: compact.offsets[first], quote: quote, ordinal: ordinal, total: total,
            share: Double(first) / total1, underlineFrom: underlineFrom, length: length,
            word: wordIndex - first, wordLength: max(1, wordEnd - wordIndex),
            wordQuote: wordQuote, wordShare: Double(wordIndex) / total1)
    }

    /// The sentence around `offset`, within `section` and the search window.
    static func sentenceRange(in whole: NSString, at offset: Int, within section: NSRange) -> NSRange {
        let low = max(section.location, offset - window)
        let high = min(section.location + section.length, offset + window)
        var found = NSRange(location: offset, length: 1)
        whole.enumerateSubstrings(
            in: NSRange(location: low, length: high - low),
            options: [.bySentences, .substringNotRequired]
        ) { _, range, _, stop in
            if range.location <= offset, offset < range.location + range.length {
                found = range
                stop.pointee = true
            } else if range.location > offset {
                stop.pointee = true
            }
        }
        return found
    }

    /// How many times `quote` starts before `index`, and in all (capped).
    static func occurrences(of quote: String, in units: NSString, before index: Int) -> (Int, Int) {
        guard !quote.isEmpty else { return (0, 0) }
        var before = 0, total = 0
        var from = 0
        while from < units.length, total < maxOccurrences {
            let hit = units.range(of: quote, options: .literal,
                                  range: NSRange(location: from, length: units.length - from))
            guard hit.location != NSNotFound else { break }
            if hit.location < index { before += 1 }
            total += 1
            from = hit.location + 1
        }
        return (before, total)
    }
}
