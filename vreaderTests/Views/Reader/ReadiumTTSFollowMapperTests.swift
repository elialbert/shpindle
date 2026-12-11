// Purpose: Feature #42 WI-10b — unit tests for `ReadiumTTSFollowMapper`, the
// pure flat-UTF16-offset → (spine href, intra-spine fraction) mapper + the
// follow-throttle decision that drives the Readium navigator to track the
// spoken position. The mapping is the crux + most bug-prone part (off-by-one at
// spine boundaries, the extraction-alignment contract), so this is the
// highest-value test in the WI.
//
// The per-spine offset table MUST mirror `ReaderAICoordinator.loadBookTextContent`'s
// EPUB concatenation EXACTLY: per-spine `stripHTML` + trim, SKIP empties, join
// with "\n\n" (2 UTF-16 units between adjacent non-empty entries). These tests
// pin both the table builder (skip-empty + separator accounting) and the
// offset→fraction math.
//
// @coordinates-with vreader/Views/Reader/ReadiumTTSFollowMapper.swift

#if canImport(UIKit)
import Testing
import Foundation
@testable import vreader

@Suite("ReadiumTTSFollowMapper (WI-10b)")
struct ReadiumTTSFollowMapperTests {

    // MARK: - Table builder (extraction-alignment contract)

    @Test func build_skipsEmptySpines_andAccountsForSeparator() {
        // Three spine docs; the middle one strips to empty (only whitespace).
        let entries = ReadiumTTSFollowMapper.buildEntries(spineTexts: [
            (href: "a.xhtml", text: "Hello"),   // 5 UTF-16
            (href: "b.xhtml", text: "   "),      // trims to empty → skipped
            (href: "c.xhtml", text: "World!"),   // 6 UTF-16
        ])
        // Two non-empty entries; "Hello" + "\n\n" + "World!"
        #expect(entries.count == 2)
        #expect(entries[0].href == "a.xhtml")
        #expect(entries[0].start == 0)
        #expect(entries[0].length == 5)
        // separator is 2 UTF-16 units: "World!" starts at 5 + 2 = 7
        #expect(entries[1].href == "c.xhtml")
        #expect(entries[1].start == 7)
        #expect(entries[1].length == 6)
    }

    @Test func build_emptyInput_yieldsNoEntries() {
        #expect(ReadiumTTSFollowMapper.buildEntries(spineTexts: []).isEmpty)
        #expect(ReadiumTTSFollowMapper.buildEntries(spineTexts: [
            (href: "a.xhtml", text: ""),
            (href: "b.xhtml", text: "   \n  "),
        ]).isEmpty)
    }

    @Test func build_concatMatchesJoinedText() {
        // The cumulative offsets must reproduce the same string the TTS engine
        // is reading (joined with "\n\n", skipping empties).
        let spineTexts = [
            (href: "a.xhtml", text: "One"),
            (href: "b.xhtml", text: ""),       // skipped
            (href: "c.xhtml", text: "Two"),
            (href: "d.xhtml", text: "Three"),
        ]
        let entries = ReadiumTTSFollowMapper.buildEntries(spineTexts: spineTexts)
        let joined = ["One", "Two", "Three"].joined(separator: "\n\n")
        // Each entry's [start, start+length) slices back to its own text.
        let utf16 = Array(joined.utf16)
        for (entry, expected) in zip(entries, ["One", "Two", "Three"]) {
            let slice = Array(utf16[entry.start..<(entry.start + entry.length)])
            #expect(String(utf16CodeUnits: slice, count: slice.count) == expected)
        }
    }

    // MARK: - locate(offset:) — the mapping crux

    private func threeSpineMapper() -> ReadiumTTSFollowMapper {
        // "AAAA" + "\n\n" + "BBBBBBBB" + "\n\n" + "CC"
        // a: [0,4)  b: [6,14)  c: [16,18)
        ReadiumTTSFollowMapper(entries: ReadiumTTSFollowMapper.buildEntries(spineTexts: [
            (href: "a.xhtml", text: "AAAA"),
            (href: "b.xhtml", text: "BBBBBBBB"),
            (href: "c.xhtml", text: "CC"),
        ]))
    }

    @Test func locate_offsetInFirstSpine() {
        let m = threeSpineMapper()
        let r = m.locate(offset: 0)
        #expect(r?.href == "a.xhtml")
        #expect(r?.fraction == 0.0)
        let mid = m.locate(offset: 2)
        #expect(mid?.href == "a.xhtml")
        #expect(mid?.fraction == 0.5) // 2/4
    }

    @Test func locate_offsetInSecondSpine() {
        let m = threeSpineMapper()
        // offset 10 is in b [6,14): (10-6)/8 = 0.5
        let r = m.locate(offset: 10)
        #expect(r?.href == "b.xhtml")
        #expect(r?.fraction == 0.5)
    }

    @Test func locate_offsetInThirdSpine() {
        let m = threeSpineMapper()
        // offset 17 is in c [16,18): (17-16)/2 = 0.5
        let r = m.locate(offset: 17)
        #expect(r?.href == "c.xhtml")
        #expect(r?.fraction == 0.5)
    }

    @Test func locate_offsetExactlyAtSpineStartBoundary() {
        let m = threeSpineMapper()
        // offset 6 is the FIRST char of b → fraction 0.0 in b (not end of a)
        let r = m.locate(offset: 6)
        #expect(r?.href == "b.xhtml")
        #expect(r?.fraction == 0.0)
        // offset 16 is the FIRST char of c
        let c = m.locate(offset: 16)
        #expect(c?.href == "c.xhtml")
        #expect(c?.fraction == 0.0)
    }

    @Test func locate_offsetInSeparatorGap_belongsToPrecedingSpine() {
        let m = threeSpineMapper()
        // offsets 4,5 are the "\n\n" between a and b — clamp to END of a
        // (fraction 1.0) rather than dropping, so the follow doesn't stall.
        let r = m.locate(offset: 4)
        #expect(r?.href == "a.xhtml")
        #expect(r?.fraction == 1.0)
        let r5 = m.locate(offset: 5)
        #expect(r5?.href == "a.xhtml")
        #expect(r5?.fraction == 1.0)
    }

    @Test func locate_offsetPastEnd_clampsToLastSpineFraction1() {
        let m = threeSpineMapper()
        // last content char is at 17; total joined length is 18.
        let atEnd = m.locate(offset: 18)
        #expect(atEnd?.href == "c.xhtml")
        #expect(atEnd?.fraction == 1.0)
        let way = m.locate(offset: 9999)
        #expect(way?.href == "c.xhtml")
        #expect(way?.fraction == 1.0)
    }

    @Test func locate_negativeOffset_clampsToFirstSpineFraction0() {
        let m = threeSpineMapper()
        let r = m.locate(offset: -5)
        #expect(r?.href == "a.xhtml")
        #expect(r?.fraction == 0.0)
    }

    @Test func locate_emptyMapper_returnsNil() {
        let m = ReadiumTTSFollowMapper(entries: [])
        #expect(m.locate(offset: 0) == nil)
        #expect(m.locate(offset: 100) == nil)
    }

    @Test func locate_singleSpine() {
        let m = ReadiumTTSFollowMapper(entries: ReadiumTTSFollowMapper.buildEntries(
            spineTexts: [(href: "only.xhtml", text: "0123456789")]))
        #expect(m.locate(offset: 0)?.href == "only.xhtml")
        #expect(m.locate(offset: 0)?.fraction == 0.0)
        #expect(m.locate(offset: 5)?.fraction == 0.5)
        #expect(m.locate(offset: 10)?.fraction == 1.0) // past end clamps
    }

    // MARK: - Throttle decision

    /// Two 100-unit spines: "a" at 0..<100, "b" at 102..<202.
    private static let ab = ReadiumTTSFollowMapper(entries: [
        .init(href: "a.xhtml", start: 0, length: 100),
        .init(href: "b.xhtml", start: 102, length: 100),
    ])
    private static let threshold = 0.08

    // MARK: - Ordering and throttle (task 0126)

    @Test func isBehind_ordersBySpineThenFraction() {
        let m = Self.ab
        #expect(m.isBehind((href: "a.xhtml", fraction: 0.9), (href: "b.xhtml", fraction: 0.0)))
        #expect(m.isBehind((href: "b.xhtml", fraction: 0.2), (href: "b.xhtml", fraction: 0.3)))
        #expect(!m.isBehind((href: "b.xhtml", fraction: 0.3), (href: "b.xhtml", fraction: 0.3)))
        #expect(!m.isBehind((href: "b.xhtml", fraction: 0.0), (href: "a.xhtml", fraction: 0.9)))
        #expect(!m.isBehind((href: "gone.xhtml", fraction: 0.0), (href: "a.xhtml", fraction: 0.9)))
    }

    @Test func hasAdvanced_sameSpine_needsTheThreshold() {
        let m = Self.ab
        let from = (href: "a.xhtml", fraction: 0.50)
        #expect(!m.hasAdvanced((href: "a.xhtml", fraction: 0.55), past: from, fractionThreshold: Self.threshold))
        #expect(m.hasAdvanced((href: "a.xhtml", fraction: 0.62), past: from, fractionThreshold: Self.threshold))
        #expect(!m.hasAdvanced((href: "a.xhtml", fraction: 0.40), past: from, fractionThreshold: Self.threshold))
    }

    @Test func hasAdvanced_laterSpine_always_earlierSpine_never() {
        let m = Self.ab
        #expect(m.hasAdvanced((href: "b.xhtml", fraction: 0.0), past: (href: "a.xhtml", fraction: 0.99),
                              fractionThreshold: Self.threshold))
        #expect(!m.hasAdvanced((href: "a.xhtml", fraction: 0.99), past: (href: "b.xhtml", fraction: 0.0),
                               fractionThreshold: Self.threshold))
    }

    /// Round 1 P2: from 0.95, a +0.08 advance is impossible inside the chapter.
    /// The step shrinks near the end so the chapter tail still turns its pages.
    @Test func hasAdvanced_chapterTail_isReachable() {
        let m = Self.ab
        let tail = (href: "a.xhtml", fraction: 0.95)
        #expect(!m.hasAdvanced((href: "a.xhtml", fraction: 0.97), past: tail, fractionThreshold: Self.threshold))
        #expect(m.hasAdvanced((href: "a.xhtml", fraction: 0.98), past: tail, fractionThreshold: Self.threshold))
        #expect(m.hasAdvanced((href: "a.xhtml", fraction: 1.0), past: tail, fractionThreshold: Self.threshold))
    }

    // MARK: - Session (task 0126)

    private func spoken(_ offset: Int) -> ReadiumTTSFollowMapper.Target {
        Self.ab.locate(offset: offset)!
    }

    private func decide(
        _ session: inout ReadiumTTSFollowSession, _ offset: Int
    ) -> ReadiumTTSFollowSession.Action {
        session.decide(spoken(offset), mapper: Self.ab, fractionThreshold: Self.threshold)
    }

    /// Starting read aloud never moves the reader: speech at and just after the
    /// start stays put, wherever the page's layout progression puts it.
    @Test func session_startDoesNotNavigate() {
        var session = ReadiumTTSFollowSession(revision: 1, startOffset: 132)  // b at 0.30
        #expect(decide(&session, 132) == .stay)
        #expect(decide(&session, 139) == .stay)
        #expect(decide(&session, 141) == .navigate(recordBack: true))  // b 0.39
    }

    /// Round 1 P2: the floor is the spoken start (text fractions), not the page's
    /// layout progression. A page progression of 0.36 for text at 0.30 used to
    /// leave speech between them unfollowed and, the other way round, could
    /// navigate on the first word. Either way the session only sees text space.
    @Test func session_floorIsTheSpokenStart_notTheLayoutProgression() {
        var session = ReadiumTTSFollowSession(revision: 1, startOffset: 132)
        #expect(decide(&session, 132) == .stay)
        #expect(session.start?.href == "b.xhtml")
        #expect(session.start?.fraction == 0.30)
    }

    @Test func session_neverFollowsBackwards() {
        var session = ReadiumTTSFollowSession(revision: 1, startOffset: 150)  // b 0.48
        #expect(decide(&session, 170) == .navigate(recordBack: true))  // b 0.68
        #expect(decide(&session, 140) == .stay)  // behind the last move
        #expect(decide(&session, 50) == .stay)   // earlier chapter
        #expect(decide(&session, 180) == .navigate(recordBack: false))
    }

    @Test func session_chapterTailThenNextChapter() {
        var session = ReadiumTTSFollowSession(revision: 1, startOffset: 95)  // a 0.95
        #expect(decide(&session, 97) == .stay)
        #expect(decide(&session, 98) == .navigate(recordBack: true))
        #expect(decide(&session, 103) == .navigate(recordBack: false))  // b
    }

    /// Round 1 P2: pause/resume and background/foreground resync the cursor but
    /// must not record Back again in the same session.
    @Test func session_resyncKeepsBackRecordedOnce() {
        var session = ReadiumTTSFollowSession(revision: 1, startOffset: 10)
        #expect(decide(&session, 30) == .navigate(recordBack: true))
        session.resync()  // pause → resume
        #expect(decide(&session, 32) == .navigate(recordBack: false))  // catches up
        session.resync()  // background → foreground
        #expect(decide(&session, 60) == .navigate(recordBack: false))
        #expect(session.recordedBack)
    }

    /// Review r2 regression: start .10, follow to .70, skip back to .40, resume.
    /// The resync must not forget .70: nothing behind it is followed.
    @Test func session_skipBackThenResume_neverNavigatesBackwards() {
        var session = ReadiumTTSFollowSession(revision: 1, startOffset: 10)  // a .10
        #expect(decide(&session, 70) == .navigate(recordBack: true))       // a .70
        #expect(decide(&session, 40) == .stay)                              // skip back
        session.resync()                                                    // pause → resume
        #expect(decide(&session, 40) == .stay)
        #expect(decide(&session, 55) == .stay)
        #expect(session.furthest?.fraction == 0.70)
        // Once speech is past the furthest place, the page catches up at once.
        #expect(decide(&session, 71) == .navigate(recordBack: false))
    }

    @Test func session_resyncBeforeAnyFollow_keepsTheThrottle() {
        var session = ReadiumTTSFollowSession(revision: 1, startOffset: 10)
        session.resync()
        #expect(decide(&session, 12) == .stay)
        #expect(decide(&session, 19) == .navigate(recordBack: true))
    }

    @Test func session_afterResync_doesNotGoBehindTheStart() {
        var session = ReadiumTTSFollowSession(revision: 1, startOffset: 150)
        session.resync()
        #expect(decide(&session, 120) == .stay)
    }

    @Test func newSession_recordsBackAgain() {
        var first = ReadiumTTSFollowSession(revision: 1, startOffset: 10)
        #expect(decide(&first, 30) == .navigate(recordBack: true))
        var second = ReadiumTTSFollowSession(revision: 2, startOffset: 120)
        #expect(decide(&second, 140) == .navigate(recordBack: true))
    }

    // MARK: - Extraction-alignment contract (the crux risk)

    /// The mapper table MUST be built from the SAME stripper + concatenation the
    /// TTS engine reads (`ReaderAICoordinator.loadBookTextContent`:
    /// `EPUBTextExtractor.stripHTML` → trim → skip empties → join "\n\n"). This
    /// test drives the REAL `stripHTML` so a future change to either side that
    /// breaks alignment is caught here — an offset into the joined feed must map
    /// to the spine whose text actually contains it.
    @Test func alignment_realStripHTML_offsetMapsToCorrectSpine() {
        let xhtmls = [
            ("ch1.xhtml", "<html><body><p>Alpha bravo charlie.</p></body></html>"),
            ("ch2.xhtml", "<html><body><img src=\"x.png\"/></body></html>"), // strips empty
            ("ch3.xhtml", "<html><body><p>Delta echo foxtrot golf.</p></body></html>"),
        ]
        // Reproduce the TTS feed exactly.
        var parts: [String] = []
        var spineTexts: [(href: String, text: String)] = []
        for (href, html) in xhtmls {
            let plain = EPUBTextExtractor.stripHTML(html)
            spineTexts.append((href: href, text: plain))
            let trimmed = plain.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { parts.append(trimmed) }
        }
        let feed = parts.joined(separator: "\n\n")
        let mapper = ReadiumTTSFollowMapper(
            entries: ReadiumTTSFollowMapper.buildEntries(spineTexts: spineTexts))

        // ch2 stripped empty → only ch1 + ch3 in the feed.
        #expect(mapper.locate(offset: 0)?.href == "ch1.xhtml")
        // An offset inside the "Delta echo..." region must map to ch3, not ch1/ch2.
        let deltaStart = (feed as NSString).range(of: "Delta").location
        #expect(deltaStart != NSNotFound)
        #expect(mapper.locate(offset: deltaStart)?.href == "ch3.xhtml")
        // The last char of the feed maps to ch3 at fraction near 1.0.
        let endTarget = mapper.locate(offset: feed.utf16.count - 1)
        #expect(endTarget?.href == "ch3.xhtml")
    }

    // MARK: - Off-main builder (Gate-4 round-1 Medium: parser walk off @MainActor)

    /// The `nonisolated` parser-walk builder must produce the SAME entry table as
    /// the direct `buildEntries(spineTexts:)` over the stripped + skip-empty feed,
    /// and a spine the parser can't read must contribute empty text (skipped),
    /// matching the TTS feed's `try?` skip in `loadBookTextContent`.
    @Test func buildEntries_offMainParserWalk_matchesDirectFeed() async throws {
        let parser = MockEPUBParser()
        await parser.setSpineContent([
            "ch1.xhtml": "<html><body><p>Alpha bravo.</p></body></html>",
            "ch2.xhtml": "<html><body><img src=\"x.png\"/></body></html>", // strips empty
            // ch3 intentionally absent → parser throws resourceNotFound → empty
        ])
        await parser.forceOpen()
        let entries = await ReadiumTTSFollowMapper.buildEntries(
            spineHrefs: ["ch1.xhtml", "ch2.xhtml", "ch3.xhtml"], parser: parser)
        // Only ch1 produced non-empty text.
        #expect(entries.count == 1)
        #expect(entries[0].href == "ch1.xhtml")
        #expect(entries[0].start == 0)
        #expect(entries[0].length == EPUBTextExtractor.stripHTML(
            "<html><body><p>Alpha bravo.</p></body></html>"
        ).trimmingCharacters(in: .whitespacesAndNewlines).utf16.count)
    }
}
#endif
