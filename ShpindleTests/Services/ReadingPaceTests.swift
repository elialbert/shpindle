// Purpose: Task 0243 — the rebuilt time-left estimator: cold start, per-book
// shrinkage toward the global pace, robust handling of odd pages, the
// adaptive idle cut, font changes, migration of 0108 values, bounded state
// and the shown figure's stability.

import Foundation
import Testing
@testable import Shpindle

@Suite("ReadingPace (0243)")
struct ReadingPaceTests {
    static let book = 1_000_000.0
    static let t0 = Date(timeIntervalSince1970: 2_000_000)

    /// Turns `count` pages of `chars` characters, `seconds` apiece.
    @discardableResult
    static func read(
        _ e: inout ReadingSpeedEstimator, pages count: Int, chars: Double = 1_500,
        every seconds: Double, from start: Double = 0.1, at begin: Date = t0
    ) -> (progress: Double, time: Date) {
        var progress = start
        var time = begin
        e.observe(progress: progress, at: time, bookChars: book, isPageTurn: false)
        for _ in 0..<count {
            progress += chars / book
            time += seconds
            e.observe(progress: progress, at: time, bookChars: book, isPageTurn: true)
        }
        return (progress, time)
    }

    static func pace(_ cpm: Double, samples: Int, spread: Double? = 0.1) -> StoredReadingSpeed {
        StoredReadingSpeed(charsPerMinute: cpm, samples: samples, spread: spread)
    }

    // MARK: Cold start

    @Test func coldStartNeedsTwoPagesThenTracksTheReader() throws {
        var e = ReadingSpeedEstimator(global: nil, book: nil)
        #expect(e.trustedSpeed == nil)
        Self.read(&e, pages: 1, every: 60)
        #expect(e.trustedSpeed == nil)
        Self.read(&e, pages: 1, every: 60, from: 0.2)
        let speed = try #require(e.trustedSpeed)
        #expect(abs(speed - 1_500) < 75)  // steady pages: about the page speed
        #expect(abs(try #require(e.book?.charsPerMinute) - 1_500) < 1)
        #expect(e.global?.samples == 2 && e.book?.samples == 2)
    }

    // MARK: Per-book shrinkage

    @Test func newBookStartsAtTheGlobalPaceAndMovesToItsOwn() throws {
        // A reader at 1 000 cpm over many books opens a denser book read at 2 000.
        var e = ReadingSpeedEstimator(global: Self.pace(1_000, samples: 300), book: nil)
        let start = try #require(e.trustedSpeed)
        #expect(abs(start - 1_000) < 30)
        var at = Self.read(&e, pages: 1, every: 45)  // 2 000 cpm
        let afterOne = try #require(e.trustedSpeed)
        #expect(afterOne > start && afterOne < 1_200)  // one page barely moves it
        at = Self.read(&e, pages: 30, every: 45, from: at.progress, at: at.time)
        let afterThirty = try #require(e.trustedSpeed)
        #expect(afterThirty > 1_300 && afterThirty < 2_000)  // mostly its own now
        Self.read(&e, pages: 200, every: 45, from: at.progress, at: at.time)
        #expect(abs(try #require(e.trustedSpeed) - 2_000) < 200)
        // The global pace moved too, but less than the book's.
        let global = try #require(e.global?.charsPerMinute)
        #expect(global > 1_000 && global < (e.book?.charsPerMinute ?? 0))
    }

    @Test func eachBookKeepsItsOwnPace() throws {
        let global = Self.pace(1_500, samples: 300)
        let slow = ReadingSpeedEstimator(global: global, book: Self.pace(900, samples: 120))
        let fast = ReadingSpeedEstimator(global: global, book: Self.pace(2_400, samples: 120))
        #expect(try #require(slow.trustedSpeed) < 1_000)
        #expect(try #require(fast.trustedSpeed) > 2_000)
    }

    @Test func noShrinkageWithoutAGlobalPace() throws {
        let e = ReadingSpeedEstimator(global: nil, book: Self.pace(1_200, samples: 3))
        #expect(abs(try #require(e.trustedSpeed) - 1_200) < 30)
    }

    // MARK: Outliers

    @Test func oneSlowPageBarelyMovesThePace() throws {
        var robust = ReadingSpeedEstimator(global: nil, book: nil)
        var at = Self.read(&robust, pages: 20, every: 60)
        let before = try #require(robust.trustedSpeed)
        // Read one page at a third of the pace (not long enough to be idle).
        at.progress += 1_500 / Self.book
        at.time += 180
        #expect(robust.observe(progress: at.progress, at: at.time, bookChars: Self.book, isPageTurn: true) == .sampled)
        let after = try #require(robust.trustedSpeed)
        #expect(after < before)
        #expect((before - after) / before < 0.02)
    }

    @Test func clippingLimitsWhatAnOddPageDoes() throws {
        var plain = ReadingSpeedEstimator.Tuning.standard
        plain.clipSpreads = 0
        var robust = ReadingSpeedEstimator(global: nil, book: nil)
        var unclipped = ReadingSpeedEstimator(global: nil, book: nil, tuning: plain)
        for estimator in [0, 1] {
            var e = estimator == 0 ? robust : unclipped
            let at = Self.read(&e, pages: 10, every: 60)
            e.observe(progress: at.progress + 1_500 / Self.book, at: at.time + 7,
                      bookChars: Self.book, isPageTurn: true)  // flicked past
            if estimator == 0 { robust = e } else { unclipped = e }
        }
        let r = try #require(robust.trustedSpeed), u = try #require(unclipped.trustedSpeed)
        #expect(r < u)
        #expect(r < 1_500 * 1.1)
    }

    // MARK: Idle gaps

    @Test func fastReaderIdlePageUnderTheOldFixedCutIsDropped() throws {
        // 15 s pages: a 150 s page was "reading" under the 180 s cut.
        var e = ReadingSpeedEstimator(global: nil, book: nil)
        var at = Self.read(&e, pages: 10, every: 15)
        let before = try #require(e.trustedSpeed)
        #expect(e.idleCut(chars: 1_500) < 100)
        at.progress += 1_500 / Self.book
        #expect(e.observe(progress: at.progress, at: at.time + 150, bookChars: Self.book, isPageTurn: true)
                == .tooSlow)
        #expect(e.trustedSpeed == before)
    }

    @Test func slowDensePagesOverThreeMinutesStillCount() {
        // 4 000-char pages at 1 000 cpm take 4 minutes each.
        var e = ReadingSpeedEstimator(global: Self.pace(1_000, samples: 100), book: nil)
        #expect(e.idleCut(chars: 4_000) > 240)
        var progress = 0.1
        e.observe(progress: progress, at: Self.t0, bookChars: Self.book, isPageTurn: false)
        progress += 4_000 / Self.book
        #expect(e.observe(progress: progress, at: Self.t0 + 240, bookChars: Self.book, isPageTurn: true)
                == .sampled)
    }

    @Test func idleCutIsBoundedAndFixedUntilThereIsAPace() {
        let cold = ReadingSpeedEstimator(global: nil, book: nil)
        #expect(cold.idleCut(chars: 1_500) == ReadingSpeedEstimator.maxPageSeconds)
        let fast = ReadingSpeedEstimator(global: Self.pace(15_000, samples: 100), book: nil)
        #expect(fast.idleCut(chars: 100) == ReadingSpeedEstimator.Tuning.standard.idleFloor)
        let slow = ReadingSpeedEstimator(global: Self.pace(60, samples: 100), book: nil)
        #expect(slow.idleCut(chars: 8_000) == ReadingSpeedEstimator.Tuning.standard.idleCeiling)
    }

    // MARK: Font change

    @Test func biggerFontKeepsThePaceInCharacters() throws {
        var e = ReadingSpeedEstimator(global: nil, book: nil)
        let at = Self.read(&e, pages: 30, chars: 1_500, every: 60)  // 1 500 cpm
        let before = try #require(e.trustedSpeed)
        // Font up: half the characters a page, half the time a page.
        Self.read(&e, pages: 30, chars: 750, every: 30, from: at.progress, at: at.time + 10)
        let after = try #require(e.trustedSpeed)
        #expect(abs(after - before) / before < 0.02)
    }

    // MARK: Persistence migration

    @Test func valuesStoredBefore0243LoadAndKeepTheirHistory() throws {
        let suite = "ReadingPaceTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        // Exactly what 0108-0120 wrote.
        defaults.set(Data(#"{"charsPerMinute":1200,"samples":1000}"#.utf8), forKey: ReadingSpeedStore.globalKey)
        defaults.set(Data(#"{"charsPerMinute":1800,"samples":37}"#.utf8),
                     forKey: ReadingSpeedStore.bookKeyPrefix + "book")
        let store = ReadingSpeedStore(defaults: defaults)
        let global = try #require(store.global())
        let book = try #require(store.book("book"))
        #expect(global == StoredReadingSpeed(charsPerMinute: 1_200, samples: 1_000, spread: nil))
        #expect(book.spread == nil)
        // A figure at once, from the book's own pace shrunk a little to the global.
        let e = ReadingSpeedEstimator(global: global, book: book)
        let speed = try #require(e.trustedSpeed)
        #expect(speed > 1_300 && speed < 1_800)
        // Old evidence is capped at the window, so new pages still move it.
        #expect(e.global?.samples == ReadingSpeedEstimator.Tuning.standard.globalWindow)
        // The next save writes the new shape, which reads back.
        store.save(global: e.global, book: e.book, forBook: "book")
        #expect(store.global()?.spread == ReadingSpeedEstimator.defaultSpread)
    }

    // MARK: Bounded, O(1)

    @Test func stateStaysSmallAfterAVeryLongBook() throws {
        var e = ReadingSpeedEstimator(global: nil, book: nil)
        Self.read(&e, pages: 600, every: 50, from: 0.0)
        let book = try #require(e.book), global = try #require(e.global)
        #expect(book.samples == ReadingSpeedEstimator.Tuning.standard.bookWindow)
        #expect(global.samples == ReadingSpeedEstimator.Tuning.standard.globalWindow)
        #expect(try JSONEncoder().encode(book).count < 200)
    }
}

@Suite("TimeLeftDisplay (0243)")
struct TimeLeftDisplayTests {
    @Test func dropsShowAtOnceAndSmallRisesAreHeld() {
        var d = TimeLeftDisplay()
        #expect(d.update(3_600, holdRises: true) == 3_600)
        #expect(d.update(3_540, holdRises: true) == 3_540)
        // A slow page: +90 s is held while reading forward...
        #expect(d.update(3_630, holdRises: true) == 3_540)
        // ...a clear rise (over 5 % and 2 min) shows.
        #expect(d.update(3_900, holdRises: true) == 3_900)
    }

    @Test func jumpsShowTheNewFigureEvenWhenHigher() {
        var d = TimeLeftDisplay()
        d.update(3_600, holdRises: true)
        #expect(d.update(3_650, holdRises: false) == 3_650)
    }

    @Test func resetForgetsTheShownFigure() {
        var d = TimeLeftDisplay()
        d.update(3_600, holdRises: true)
        d.reset()
        #expect(d.update(3_650, holdRises: true) == 3_650)
    }

    @Test(arguments: [
        (89 * 60.0, "1h 29m left"), (95 * 60.0 + 100, "1h 35m left"),
        (6 * 3_600.0 + 42 * 60, "6h 40m left"), (6 * 3_600.0 + 43 * 60, "6h 45m left"),
    ] as [(Double, String)])
    func longFiguresMoveInFiveMinuteSteps(_ seconds: Double, _ expected: String) {
        #expect(TimeLeftFormatter.compact(seconds: seconds) == expected)
    }
}

@Suite("ReadingPace log sample (0243)")
struct ReadingPaceLogSampleTests {
    @Test func lastSampleDescribesOnlyThisTurn() {
        var e = ReadingSpeedEstimator(global: nil, book: nil)
        let t0 = ReadingPaceTests.t0, book = ReadingPaceTests.book
        e.observe(progress: 0.1, at: t0, bookChars: book, isPageTurn: false)
        e.observe(progress: 0.1015, at: t0 + 60, bookChars: book, isPageTurn: true)
        #expect(e.lastSample?.seconds == 60)
        // A backward turn never reaches the gates: no stale page in the log.
        e.observe(progress: 0.1, at: t0 + 70, bookChars: book, isPageTurn: true)
        #expect(e.lastSample == nil)
    }
}
