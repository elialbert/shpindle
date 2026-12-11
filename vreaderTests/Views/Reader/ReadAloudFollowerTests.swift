// Purpose: Task 0133 review r2 — the follow-along step against a fake page.
// A placement reply or a queued page move released after Stop, a new start or
// a chapter change must neither move the page nor draw an underline; a
// covered word collapses the bar instead of turning; a long sentence's
// underline moves with the speech.
//
// @coordinates-with: ReadAloudFollower.swift, ReadiumReaderCoordinator+ReadAloudFollow.swift

#if canImport(UIKit)
import Testing
import Foundation
import ReadiumShared
@testable import vreader

@MainActor
@Suite("Read-aloud follow step (task 0133)", .serialized)
struct ReadAloudFollowerTests {

    /// A page whose `place` reply and page moves the test releases by hand.
    @MainActor
    final class FakePage {
        var shown: ReadiumShared.Locator?
        var reply: ReadAloudPlacement?
        var holdPlace = false
        var holdMoves = false
        private var gates: [CheckedContinuation<Void, Never>] = []
        private(set) var underlines: [String?] = []
        private(set) var turns = 0
        private(set) var jumps = 0
        private(set) var places = 0

        var waiting: Int { gates.count }

        func release() {
            let open = gates
            gates = []
            open.forEach { $0.resume() }
        }

        private func hold() async {
            await withCheckedContinuation { gates.append($0) }
        }

        var actions: ReadAloudPageActions {
            ReadAloudPageActions(
                shown: { [unowned self] in shown },
                place: { [unowned self] _, _ in
                    places += 1
                    if holdPlace { await hold() }
                    return reply
                },
                underline: { [unowned self] quote, _ in underlines.append(quote?.highlight) },
                turnForward: { [unowned self] isCurrent in
                    if holdMoves { await hold() }
                    // The real reader asks right before Readium moves.
                    guard isCurrent() else { return false }
                    turns += 1
                    return true
                },
                jump: { [unowned self] _, _, isCurrent in
                    if holdMoves { await hold() }
                    guard isCurrent() else { return false }
                    jumps += 1
                    return true
                })
        }
    }

    private static let text = String(repeating: "The keeper counts the tide. ", count: 40)

    private static func locator(_ href: String, _ progression: Double = 0.5) -> ReadiumShared.Locator {
        ReadiumShared.Locator(
            href: RelativeURL(path: href)!, mediaType: .xhtml, locations: .init(progression: progression))
    }

    private static func quote(_ text: String) -> ReadAloudPlacement.Quote {
        ReadAloudPlacement.Quote(selector: "#p", highlight: text, before: "", after: "", unique: true)
    }

    private func setUp() -> (TTSService, FakePage, ReadAloudFollowState, ReadAloudFollowContext) {
        let tts = TTSService(synthesizerFactory: { MockSpeechSynthesizer() })
        tts.startReading(text: Self.text, fromOffset: 0)
        let mapper = ReadiumTTSFollowMapper(entries: [
            .init(href: "ch1.xhtml", start: 0, length: (Self.text as NSString).length),
        ])
        let page = FakePage()
        page.shown = Self.locator("OEBPS/ch1.xhtml")
        page.reply = ReadAloudPlacement(
            position: .after, pages: 1, atEnd: false,
            sentence: Self.quote("The keeper counts the tide."), word: Self.quote("keeper"))
        let state = ReadAloudFollowState()
        state.begin(revision: tts.readingStartRevision)
        let context = ReadAloudFollowContext(
            tts: tts, mapper: mapper, page: page.actions,
            lastKnown: { nil },
            chapterOf: { $0.href.string.hasSuffix("ch1.xhtml") ? "ch1.xhtml" : "ch2.xhtml" },
            recordBack: { _ in },
            otherChapter: { _, _ in (nil, nil) })
        return (tts, page, state, context)
    }

    private func waitForHold(_ page: FakePage) async {
        for _ in 0..<1000 where page.waiting == 0 { await Task.yield() }
        #expect(page.waiting > 0)
    }

    @Test func control_aPlacementOnTheNextPage_underlinesAndTurns() async {
        let (_, page, state, context) = setUp()
        let step = await state.step(40, context)
        #expect(step == .turnForward)
        #expect(page.turns == 1)
        #expect(page.underlines == ["The keeper counts the tide."])
    }

    @Test func delayedPlacementAfterStop_doesNothing() async {
        let (tts, page, state, context) = setUp()
        page.holdPlace = true
        let running = Task { await state.step(40, context) }
        await waitForHold(page)
        tts.stop()
        state.end()
        page.release()
        #expect(await running.value == nil)
        #expect(page.underlines.isEmpty)
        #expect(page.turns == 0 && page.jumps == 0)
    }

    @Test func delayedPlacementAfterANewStart_doesNothing() async {
        let (tts, page, state, context) = setUp()
        page.holdPlace = true
        let running = Task { await state.step(40, context) }
        await waitForHold(page)
        tts.startReading(text: Self.text, fromOffset: 100)
        state.begin(revision: tts.readingStartRevision)
        page.release()
        #expect(await running.value == nil)
        #expect(page.underlines.isEmpty)
        #expect(page.turns == 0)
    }

    @Test func delayedPlacementAfterAChapterChange_doesNothing() async {
        let (_, page, state, context) = setUp()
        page.holdPlace = true
        let running = Task { await state.step(40, context) }
        await waitForHold(page)
        page.shown = Self.locator("OEBPS/ch2.xhtml", 0)
        page.release()
        #expect(await running.value == nil)
        #expect(page.underlines.isEmpty)
        #expect(page.turns == 0)
    }

    @Test func queuedTurnReleasedAfterStop_doesNotMove() async {
        let (tts, page, state, context) = setUp()
        page.holdMoves = true
        let running = Task { await state.step(40, context) }
        await waitForHold(page)
        tts.stop()
        state.end()
        page.release()
        _ = await running.value
        #expect(page.turns == 0)
    }

    @Test func queuedTurnReleasedAfterTheUserTurned_doesNotMove() async {
        let (_, page, state, context) = setUp()
        page.holdMoves = true
        let running = Task { await state.step(40, context) }
        await waitForHold(page)
        page.shown = Self.locator("OEBPS/ch1.xhtml", 0.6)
        page.release()
        _ = await running.value
        #expect(page.turns == 0)
    }

    /// Review r2 P1 (1): a covered word tucks the bar away; the page stays.
    @Test func coveredWord_collapsesTheBar_andStays() async {
        let (tts, page, state, context) = setUp()
        var reply = ReadAloudPlacement(
            position: .visible, pages: 0, atEnd: false,
            sentence: Self.quote("The keeper counts the tide."), word: Self.quote("keeper"))
        reply.covered = true
        page.reply = reply
        let step = await state.step(40, context)
        #expect(step == .stay)
        #expect(tts.isReadAloudBarCollapsed)
        #expect(page.turns == 0 && page.jumps == 0)
        // The next page turn brings the bar back.
        page.reply = ReadAloudPlacement(
            position: .after, pages: 1, atEnd: false,
            sentence: Self.quote("The keeper counts the tide."), word: Self.quote("keeper"))
        #expect(await state.step(60, context) == .turnForward)
        #expect(!tts.isReadAloudBarCollapsed)
    }

    /// Review r2 P2: an underline in a chapter no longer on screen is cleared.
    @Test func chapterChange_clearsTheUnderline_evenWhilePaused() async {
        let (tts, page, state, context) = setUp()
        page.reply = ReadAloudPlacement(
            position: .visible, pages: 0, atEnd: false,
            sentence: Self.quote("The keeper counts the tide."), word: Self.quote("keeper"))
        _ = await state.step(40, context)
        #expect(page.underlines == ["The keeper counts the tide."])
        tts.pause()
        state.chapterShown("OEBPS/ch1.xhtml", page: page.actions)
        #expect(page.underlines.count == 1)
        state.chapterShown("OEBPS/ch2.xhtml", page: page.actions)
        #expect(page.underlines == ["The keeper counts the tide.", nil])
    }

    /// Review r2 P1 (3): in a sentence longer than the underline window, the
    /// underline is redrawn as the speech moves through it.
    @Test func longSentence_underlineMovesWithSuccessiveOffsets() async throws {
        let long = String(repeating: "word ", count: 400) + "end."
        let ns = long as NSString
        let compact = TTSCompactText(text: ns, section: NSRange(location: 0, length: ns.length))
        var keys: [String] = []
        for offset in stride(from: 0, to: 2000, by: 250) {
            let span = try #require(TTSFollowSpan.make(in: ns, compact: compact, at: offset))
            #expect(span.underlineFrom <= span.word && span.word < span.underlineFrom + span.length)
            keys.append(span.underlineKey)
        }
        #expect(Set(keys).count >= 4)
        #expect(keys == keys.sorted { a, b in
            Int(a.split(separator: ":")[1])! <= Int(b.split(separator: ":")[1])!
        })

        // Through the follower: each new window redraws the underline.
        let tts = TTSService(synthesizerFactory: { MockSpeechSynthesizer() })
        tts.startReading(text: long, fromOffset: 0)
        let page = FakePage()
        page.shown = Self.locator("OEBPS/ch1.xhtml")
        page.reply = ReadAloudPlacement(
            position: .visible, pages: 0, atEnd: false, sentence: Self.quote("window"), word: Self.quote("word"))
        let state = ReadAloudFollowState()
        let context = ReadAloudFollowContext(
            tts: tts, mapper: ReadiumTTSFollowMapper(entries: [.init(href: "ch1.xhtml", start: 0, length: ns.length)]),
            page: page.actions, lastKnown: { nil }, chapterOf: { _ in "ch1.xhtml" },
            recordBack: { _ in }, otherChapter: { _, _ in (nil, nil) })
        state.begin(revision: tts.readingStartRevision)
        for offset in [10, 20, 400, 410, 800, 1200, 1600] { _ = await state.step(offset, context) }
        #expect(page.underlines.count >= 4)
    }
}
#endif
