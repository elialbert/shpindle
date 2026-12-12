// Purpose: Splits the text read aloud into bounded chunks (task 0116 crash fix).
// One AVSpeechUtterance holding the rest of a whole book made TextToSpeech.framework
// allocate GBs and abort; each utterance is now ~3 KB, ending at a paragraph or
// sentence boundary where one exists.
//
// @coordinates-with: TTSService.swift

import Foundation

enum TTSChunker {
    /// Target / hard maximum chunk size in UTF-16 units.
    static let maxChunkLength = 3000

    /// End (exclusive, UTF-16 offset) of the chunk starting at `start`.
    /// Always > `start` when `start < length`, and never splits a surrogate pair.
    static func chunkEnd(in text: NSString, from start: Int, maxLength: Int = maxChunkLength) -> Int {
        let length = text.length
        guard start < length else { return length }
        let hardEnd = min(length, start + max(maxLength, 2))
        if hardEnd == length { return length }
        let floor = start + (hardEnd - start) / 2
        // Prefer a paragraph break, then a sentence end, scanning back from the limit.
        var sentenceEnd: Int?
        var i = hardEnd
        while i > floor {
            let c = text.character(at: i - 1)
            if c == 0x0A, i - 2 >= start, text.character(at: i - 2) == 0x0A { return i }
            if sentenceEnd == nil {
                if Self.cjkTerminators.contains(c) { sentenceEnd = i }
                else if Self.latinTerminators.contains(c), i < length,
                        let next = Unicode.Scalar(text.character(at: i)),
                        CharacterSet.whitespacesAndNewlines.contains(next) { sentenceEnd = i }
            }
            i -= 1
        }
        if let sentenceEnd { return sentenceEnd }
        // No boundary: split at whitespace, else at the limit (off a surrogate pair).
        i = hardEnd
        while i > floor {
            if let s = Unicode.Scalar(text.character(at: i - 1)),
               CharacterSet.whitespacesAndNewlines.contains(s) { return i }
            i -= 1
        }
        let r = text.rangeOfComposedCharacterSequence(at: hardEnd - 1)
        let end = r.location + r.length > hardEnd ? r.location : hardEnd
        if end > start { return end }
        // One grapheme cluster longer than the limit: cut on a scalar boundary
        // (never inside a surrogate pair) so progress is guaranteed.
        if hardEnd > start, !UTF16.isLeadSurrogate(text.character(at: hardEnd - 1)) { return hardEnd }
        return min(length, max(hardEnd + 1, start + 1))
    }

    private static let latinTerminators: Set<unichar> = [0x2E, 0x21, 0x3F, 0x0A]   // . ! ? \n
    private static let cjkTerminators: Set<unichar> = [0x3002, 0xFF01, 0xFF1F]      // 。！？
}
