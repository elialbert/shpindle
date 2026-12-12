// Purpose: Task 0133 — read aloud's follow-along, one spoken offset at a time.
// Kept out of the SwiftUI host so it can be driven with a fake page in tests.
//
// Per step:
//   spoken offset → its chapter (mapper) and sentence (`TTSFollowSpan`)
//     → `page.place`: where the spoken word is relative to the page on screen
//     → underline the sentence (window) with a Readium decoration
//     → `ReadAloudFollowStep`: stay while the word is on the page; one page
//       forward when it is on the next; a jump only to catch up. Never back.
//   A word on the page but under the read-aloud bar collapses the bar (it
//   comes back after the next page turn); the page does not move for it.
//
// Every step is tied to its session generation and to the page it was decided
// on. A reply or a queued move that outlives either (Stop, a new start, the
// user turning the page) does nothing (review r1/r2).
//
// @coordinates-with: ReadiumEPUBHost+TTSFollow.swift,
//   ReadiumReaderCoordinator+ReadAloudFollow.swift, TTSFollowSpan.swift, TTSService.swift

#if canImport(UIKit)
import Foundation
import ReadiumShared

/// What a follow step needs from the reader.
struct ReadAloudFollowContext {
    let tts: TTSService
    let mapper: ReadiumTTSFollowMapper
    let page: ReadAloudPageActions
    /// The reader's last known location, when the navigator has none.
    let lastKnown: @MainActor () -> ReadiumShared.Locator?
    /// The OPF spine href of a Readium location.
    let chapterOf: @MainActor (ReadiumShared.Locator) -> String?
    /// Index of an OPF spine href in the full reading order, image-only items
    /// included (review r3: the mapper only knows chapters with text).
    let order: @MainActor (String) -> Int?
    /// Records Back to where reading started (once per session).
    let recordBack: @MainActor (ReadiumShared.Locator) -> Void
    /// A quote locator and a progression fallback for spoken text in a chapter
    /// not on screen.
    let otherChapter: @MainActor (Int, ReadiumTTSFollowMapper.Target) -> (ReadiumShared.Locator?, ReadiumShared.Locator?)
}

/// The follow-along's state for one reader, shared by the host's copies (a
/// SwiftUI view is a value; this is the one box they share).
@MainActor
final class ReadAloudFollowState {
    /// `TTSService.readingStartRevision` of the session followed.
    private(set) var revision: Int?
    /// Back was recorded for this session.
    var recordedBack = false
    /// The newest spoken offset not handled yet.
    var pending: Int?
    /// The loop handling `pending`, while it runs.
    var task: Task<Void, Never>?
    private var taskToken: UUID?
    /// `TTSFollowSpan.underlineKey` of the underline drawn now, and its chapter.
    private(set) var underlined: String?
    private(set) var underlinedHref: String?
    /// Bumped on every start and stop: a step begun under another generation
    /// is stale and does nothing more.
    private(set) var generation = 0
    #if DEBUG
    /// The bar was collapsed for a covered word: the next placement is checked.
    private var checkUncovered = false
    #endif

    /// A new reading session starts following from the page on screen.
    /// True when it is new.
    @discardableResult
    func begin(revision: Int) -> Bool {
        guard revision != self.revision else { return false }
        generation += 1
        self.revision = revision
        recordedBack = false
        underlined = nil
        underlinedHref = nil
        return true
    }

    /// Stop: drops any queued step and any move it was waiting to make.
    func end() {
        generation += 1
        task?.cancel()
        task = nil
        revision = nil
        pending = nil
        recordedBack = false
        underlined = nil
        underlinedHref = nil
    }

    /// Resume, return from background or remount: redraw the underline.
    func resync() {
        underlined = nil
    }

    /// The chapter on screen changed (any cause, even while paused): an
    /// underline drawn in another chapter is cleared.
    func chapterShown(_ href: String?, page: ReadAloudPageActions?) {
        guard let underlinedHref, underlinedHref != href else { return }
        page?.underline(nil, nil)
        underlined = nil
        self.underlinedHref = nil
    }

    /// The page a step was decided on: chapter and position.
    static func pageKey(_ locator: ReadiumShared.Locator?) -> String? {
        locator.map { "\($0.href.string)#\($0.locations.progression ?? -1)" }
    }

    /// Queues `offset`; one step runs at a time and only the newest offset is
    /// handled next.
    func enqueue(_ offset: Int, _ context: ReadAloudFollowContext) {
        begin(revision: context.tts.readingStartRevision)
        pending = offset
        guard task == nil else { return }
        let token = UUID()
        taskToken = token
        task = Task { @MainActor [weak self] in
            while let self, let next = self.pending, !Task.isCancelled {
                self.pending = nil
                await self.step(next, context)
            }
            if let self, self.taskToken == token { self.task = nil }
        }
    }

    /// One follow-along step. Returns what it did (nil when it stopped early).
    @discardableResult
    func step(_ offset: Int, _ c: ReadAloudFollowContext) async -> ReadAloudFollowStep? {
        let tts = c.tts, page = c.page
        guard tts.state == .speaking, let target = c.mapper.locate(offset: offset) else { return nil }
        let shown = page.shown() ?? c.lastKnown()
        let shownHref = shown.flatMap { c.chapterOf($0) }
        let sameChapter = shownHref == target.href
        let span = sameChapter
            ? c.mapper.sectionRange(forHref: target.href).flatMap { tts.followSpan(at: offset, within: $0) }
            : nil
        // Everything below acts on this page and this session only.
        let generation = self.generation
        let page0 = Self.pageKey(shown)
        let isCurrent: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            return tts.state == .speaking && self.generation == generation
                && self.revision == tts.readingStartRevision
                && Self.pageKey(page.shown()) == page0
        }
        let placement = await page.place(span, tts.readAloudBarTop)
        guard isCurrent() else { return nil }
        #if DEBUG
        if checkUncovered {
            checkUncovered = false
            ReaderRenderRecorder.readAloudCheck(
                "uncovered", source: "bar",
                passed: placement?.position == .visible && placement?.covered != true)
        }
        #endif
        updateUnderline(span: span, sentence: placement?.sentence, shown: shown, page: page)
        if placement?.covered == true, !tts.isReadAloudBarCollapsed {
            // The spoken word is on this page under the bar: move the bar, not the page.
            tts.isReadAloudBarCollapsed = true
            #if DEBUG
            checkUncovered = true
            ReaderRenderRecorder.readAloudCheck("barCollapsed", source: "bar", passed: true)
            #endif
        }
        let spokenIndex = c.order(target.href) ?? c.mapper.spineIndex(target.href)
        let shownIndex = shownHref.flatMap { c.order($0) ?? c.mapper.spineIndex($0) }
        let step = ReadAloudFollowStep.decide(
            spoken: spokenIndex, shown: shownIndex,
            adjacent: Self.noTextBetween(shownIndex, spokenIndex, c),
            placement: placement)
        guard step != .stay else { return .stay }
        if !recordedBack, let shown {
            // Back can return to where reading started; nothing goes there by itself.
            c.recordBack(shown)
            recordedBack = true
        }
        let moved: Bool
        switch step {
        case .stay:
            return .stay
        case .turnForward:
            moved = await page.turnForward(isCurrent)
        case .jump:
            if sameChapter, let word = placement?.word, word.isUsable, let shown {
                moved = await page.jump(ReadiumReaderCoordinator.readAloudLocator(word, in: shown), nil, isCurrent)
            } else {
                let (spoken, fallback) = c.otherChapter(offset, target)
                moved = await page.jump(spoken, fallback, isCurrent)
            }
        }
        // A new page: the bar comes back.
        if moved { tts.isReadAloudBarCollapsed = false }
        #if DEBUG
        let to = page.shown()
        AppLogger.tts.info("""
            follow \(String(describing: step), privacy: .public) moved=\(moved, privacy: .public) \
            offset=\(offset, privacy: .public) spoken=\(target.href, privacy: .public) \
            placement=\(placement?.position.rawValue ?? "none", privacy: .public)/\(placement?.pages ?? 0, privacy: .public) \
            from=\(Self.describe(shown), privacy: .public) to=\(Self.describe(to), privacy: .public)
            """)
        ReaderRenderRecorder.readAloudFollow(
            String(describing: step), moved: moved, quote: placement?.word.map { $0.highlight + $0.after })
        #endif
        return step
    }

    /// Whether no chapter with text lies strictly between the two reading-order
    /// indexes: from the end of `shown`, page turns (through any image-only
    /// pages) reach `spoken` next.
    static func noTextBetween(_ shown: Int?, _ spoken: Int?, _ c: ReadAloudFollowContext) -> Bool? {
        guard let shown, let spoken, spoken > shown else { return nil }
        return !c.mapper.hrefs.contains { href in
            guard let index = c.order(href) else { return false }
            return index > shown && index < spoken
        }
    }

    /// Draws the underline for `span` when it changed (sentence or window);
    /// clears it when nothing usable can be drawn (another chapter, not placed,
    /// or a quote that might land on another copy).
    private func updateUnderline(
        span: TTSFollowSpan?, sentence: ReadAloudPlacement.Quote?, shown: ReadiumShared.Locator?,
        page: ReadAloudPageActions
    ) {
        if let span, let shown, let sentence, sentence.isUsable {
            guard underlined != span.underlineKey else { return }
            page.underline(sentence, shown)
            underlined = span.underlineKey
            underlinedHref = shown.href.string
        } else if underlined != nil {
            page.underline(nil, nil)
            underlined = nil
            underlinedHref = nil
        }
    }

    #if DEBUG
    private static func describe(_ locator: ReadiumShared.Locator?) -> String {
        guard let locator else { return "none" }
        let progression = locator.locations.progression.map { String(format: "%.4f", $0) } ?? "-"
        return "\(locator.href.string)@\(progression)"
    }
    #endif
}
#endif
