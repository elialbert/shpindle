// Purpose: Task 0116 — finds sentence starts around a UTF-16 offset, for the
// lock-screen skip forward/back commands. Works on a bounded window so a
// whole-book string is never tokenized.
//
// @coordinates-with: TTSService.swift, TTSRemoteController.swift

import Foundation

enum TTSSentenceNavigator {
    /// UTF-16 units searched on either side of the offset.
    static let window = 4000
    /// Back-skip within this many units of a sentence start goes to the previous sentence.
    static let restartThreshold = 20

    /// Start of the first sentence that begins after `offset`; nil at end of text.
    static func nextSentenceStart(in text: String, after offset: Int) -> Int? {
        let ns = text as NSString
        guard offset >= 0, offset < ns.length else { return nil }
        let end = min(ns.length, offset + window)
        var result: Int?
        ns.enumerateSubstrings(in: NSRange(location: offset, length: end - offset),
                               options: [.bySentences, .substringNotRequired]) { _, range, _, stop in
            if range.location > offset { result = range.location; stop.pointee = true }
        }
        return result
    }

    /// Start of the current sentence, or of the previous one when `offset` is
    /// already near the start of the current one. 0 at the start of text.
    static func previousSentenceStart(in text: String, before offset: Int) -> Int {
        let ns = text as NSString
        guard offset > 0, ns.length > 0 else { return 0 }
        let clamped = min(offset, ns.length)
        let begin = max(0, clamped - window)
        var starts: [Int] = []
        ns.enumerateSubstrings(in: NSRange(location: begin, length: clamped - begin),
                               options: [.bySentences, .substringNotRequired]) { _, range, _, _ in
            starts.append(range.location)
        }
        guard let current = starts.last else { return begin }
        if clamped - current > restartThreshold || starts.count < 2 { return current }
        return starts[starts.count - 2]
    }
}
