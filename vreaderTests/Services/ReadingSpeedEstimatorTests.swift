// Purpose: Task 0108 — the "time left in book" speed estimator and its store.
// Pins which page turns count, what is ignored, the cold start, persistence
// and the label format.

import Foundation
import Testing
@testable import vreader

@Suite("ReadingSpeedEstimator")
struct ReadingSpeedEstimatorTests {
    // A 600 000-char book; one page = 1 500 chars = 0.0025 of the book.
    static let book = 600_000.0
    static let page = 1_500.0 / book
    static let t0 = Date(timeIntervalSince1970: 1_000_000)

    /// Turns `count` pages, `seconds` apart, starting from `start` progress.
    @discardableResult
    static func read(
        _ e: inout ReadingSpeedEstimator, pages count: Int, every seconds: Double,
        from start: Double = 0.1, at begin: Date = t0
    ) -> Double {
        var progress = start
        e.observe(progress: progress, at: begin, bookChars: book, isPageTurn: true)
        for i in 1...count {
            progress += page
            e.observe(progress: progress, at: begin + Double(i) * seconds, bookChars: book, isPageTurn: true)
        }
        return progress
    }

    @Test func steadyReadingConvergesToTheTrueSpeed() throws {
        var e = ReadingSpeedEstimator(seed: nil)
        let end = Self.read(&e, pages: 12, every: 60)  // 1 500 chars / min
        let speed = try #require(e.charsPerMinute)
        #expect(abs(speed - 1_500) < 1)
        let left = try #require(e.timeLeft(progress: end, bookChars: Self.book))
        // (1 - progress) * 600 000 / 1 500 minutes
        #expect(abs(left - (1 - end) * Self.book / 1_500 * 60) < 1)
    }

    @Test func idleGapIsIgnored() throws {
        var e = ReadingSpeedEstimator(seed: nil)
        var p = Self.read(&e, pages: 8, every: 60)
        let before = try #require(e.charsPerMinute)
        let samples = e.samples
        // Forgot the book on the table for 20 minutes.
        p += Self.page
        e.observe(progress: p, at: Self.t0 + 8 * 60 + 1_200, bookChars: Self.book, isPageTurn: true)
        #expect(e.charsPerMinute == before)
        #expect(e.samples == samples)
    }

    @Test func jumpIsIgnoredAndReanchors() throws {
        var e = ReadingSpeedEstimator(seed: nil)
        var p = Self.read(&e, pages: 8, every: 60)
        let before = try #require(e.charsPerMinute)
        let samples = e.samples
        // TOC / slider / search / link: not a page turn.
        p = 0.7
        e.observe(progress: p, at: Self.t0 + 8 * 60 + 30, bookChars: Self.book, isPageTurn: false)
        #expect(e.charsPerMinute == before)
        #expect(e.samples == samples)
        // The next real turn measures from the landing, not from before the jump.
        e.observe(progress: p + Self.page, at: Self.t0 + 8 * 60 + 90, bookChars: Self.book, isPageTurn: true)
        #expect(e.samples == samples + 1)
        #expect(abs(try #require(e.charsPerMinute) - before) < 1)
    }

    @Test func hugeForwardDeltaOnATurnIsIgnored() {
        var e = ReadingSpeedEstimator(seed: nil)
        Self.read(&e, pages: 6, every: 60)
        let samples = e.samples
        e.observe(progress: 0.9, at: Self.t0 + 6 * 60 + 60, bookChars: Self.book, isPageTurn: true)
        #expect(e.samples == samples)
    }

    @Test func backwardMovesAndSkimsAreIgnored() throws {
        var e = ReadingSpeedEstimator(seed: nil)
        var p = Self.read(&e, pages: 8, every: 60)
        let before = try #require(e.charsPerMinute)
        let samples = e.samples
        var now = Self.t0 + 8 * 60
        // Back a page.
        now += 30; p -= Self.page
        e.observe(progress: p, at: now, bookChars: Self.book, isPageTurn: true)
        #expect(e.samples == samples)
        // Skim forward at 1 s a page.
        for _ in 0..<5 {
            now += 1; p += Self.page
            e.observe(progress: p, at: now, bookChars: Self.book, isPageTurn: true)
        }
        #expect(e.samples == samples)
        #expect(e.charsPerMinute == before)
    }

    @Test func duplicateRelocationDoesNotResetTheClock() throws {
        var e = ReadingSpeedEstimator(seed: nil)
        var p = 0.1
        e.observe(progress: p, at: Self.t0, bookChars: Self.book, isPageTurn: true)
        // Same position reported again 40 s in (not a turn).
        e.observe(progress: p, at: Self.t0 + 40, bookChars: Self.book, isPageTurn: false)
        p += Self.page
        e.observe(progress: p, at: Self.t0 + 60, bookChars: Self.book, isPageTurn: true)
        #expect(abs(try #require(e.charsPerMinute) - 1_500) < 1)
    }

    @Test func interruptDropsTheAnchor() {
        var e = ReadingSpeedEstimator(seed: nil)
        var p = Self.read(&e, pages: 6, every: 60)
        let samples = e.samples
        e.interrupt()  // app went to background
        p += Self.page
        e.observe(progress: p, at: Self.t0 + 6 * 60 + 60, bookChars: Self.book, isPageTurn: true)
        #expect(e.samples == samples)
    }

    @Test func coldStartShowsNothingUntilEnoughData() throws {
        var e = ReadingSpeedEstimator(seed: nil)
        #expect(e.timeLeft(progress: 0.1, bookChars: Self.book) == nil)
        var p = 0.1
        e.observe(progress: p, at: Self.t0, bookChars: Self.book, isPageTurn: true)
        for i in 1..<ReadingSpeedEstimator.minSamples {
            p += Self.page
            e.observe(progress: p, at: Self.t0 + Double(i) * 60, bookChars: Self.book, isPageTurn: true)
            #expect(e.timeLeft(progress: p, bookChars: Self.book) == nil)
        }
        p += Self.page
        e.observe(progress: p, at: Self.t0 + Double(ReadingSpeedEstimator.minSamples) * 60,
                  bookChars: Self.book, isPageTurn: true)
        #expect(e.timeLeft(progress: p, bookChars: Self.book) != nil)
    }

    @Test func noEstimateWithoutBookLength() {
        let e = ReadingSpeedEstimator(seed: StoredReadingSpeed(charsPerMinute: 1_500, samples: 50))
        #expect(e.timeLeft(progress: 0.1, bookChars: 0) == nil)
    }
}

@Suite("ReadingSpeedStore")
struct ReadingSpeedStoreTests {
    static func makeStore() -> ReadingSpeedStore {
        let suite = "ReadingSpeedStoreTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return ReadingSpeedStore(defaults: defaults)
    }

    @Test func nothingStoredMeansNoSeed() {
        #expect(Self.makeStore().seed(forBook: "a") == nil)
    }

    @Test func perBookSpeedIsPersistedAndRestored() {
        let store = Self.makeStore()
        store.save(StoredReadingSpeed(charsPerMinute: 1_200, samples: 9), forBook: "a")
        store.save(StoredReadingSpeed(charsPerMinute: 2_000, samples: 9), forBook: "b")
        #expect(store.seed(forBook: "a") == StoredReadingSpeed(charsPerMinute: 1_200, samples: 9))
        #expect(store.seed(forBook: "b") == StoredReadingSpeed(charsPerMinute: 2_000, samples: 9))
    }

    @Test func newBookStartsFromTheGlobalDefault() throws {
        let store = Self.makeStore()
        store.save(StoredReadingSpeed(charsPerMinute: 1_200, samples: 20), forBook: "a")
        let seed = try #require(store.seed(forBook: "fresh"))
        #expect(abs(seed.charsPerMinute - 1_200) < 1)
        // A seeded fresh book shows an estimate straight away.
        let e = ReadingSpeedEstimator(seed: seed)
        #expect(e.timeLeft(progress: 0.0, bookChars: 600_000) != nil)
    }

    @Test func globalDefaultBlendsAcrossBooks() throws {
        let store = Self.makeStore()
        store.save(StoredReadingSpeed(charsPerMinute: 1_000, samples: 20), forBook: "a")
        store.save(StoredReadingSpeed(charsPerMinute: 2_000, samples: 20), forBook: "b")
        let g = try #require(store.seed(forBook: "c")).charsPerMinute
        #expect(g > 1_000 && g < 2_000)
    }

    @Test func corruptOrImplausibleValuesAreDropped() {
        let suite = "ReadingSpeedStoreTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(Data("not json".utf8), forKey: "readerSpeed.book.a")
        let store = ReadingSpeedStore(defaults: defaults)
        #expect(store.seed(forBook: "a") == nil)
        store.save(StoredReadingSpeed(charsPerMinute: .nan, samples: 5), forBook: "a")
        #expect(store.seed(forBook: "a") == nil)
    }
}

@Suite("TimeLeftFormatter")
struct TimeLeftFormatterTests {
    @Test(arguments: [
        (0.0, "1m left"), (20.0, "1m left"), (60.0, "1m left"), (45 * 60.0, "45m left"),
        (3_600.0, "1h left"), (2 * 3_600.0 + 10 * 60, "2h 10m left"),
        (2 * 3_600.0 + 29, "2h left"),
    ] as [(Double, String)])
    func compact(_ seconds: Double, _ expected: String) {
        #expect(TimeLeftFormatter.compact(seconds: seconds) == expected)
    }

    @Test func spokenForm() {
        #expect(TimeLeftFormatter.spoken(seconds: 2 * 3_600 + 10 * 60) == "2 hours 10 minutes left in book")
        #expect(TimeLeftFormatter.spoken(seconds: 3_600) == "1 hour left in book")
    }
}

@MainActor
@Suite("ReadingSpeedTracker")
struct ReadingSpeedTrackerTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func makeTracker() -> ReadingSpeedTracker {
        let tracker = ReadingSpeedTracker()
        let defaults = UserDefaults(suiteName: "RST-\(UUID().uuidString)")!
        tracker.configure(bookKey: "book", store: ReadingSpeedStore(defaults: defaults))
        tracker.setBookPositions(100)
        tracker.setEnabled(true)
        return tracker
    }

    /// Reads `pages` pages, 10 s apiece. The turn call returns at the moment of
    /// the turn and Readium reports the landing `landingDelay` later (the real
    /// device behaviour: the call has already returned by then).
    private func read(
        _ tracker: ReadingSpeedTracker, pages: Int, landingDelay: TimeInterval
    ) -> TimeLeftReadout? {
        var readout = tracker.relocated(progress: 0, now: t0)
        for i in 1...pages {
            let turnAt = t0.addingTimeInterval(Double(i) * 10)
            tracker.turnStarted()
            tracker.turnEnded(turned: true, now: turnAt)
            readout = tracker.relocated(
                progress: Double(i) / 100, now: turnAt.addingTimeInterval(landingDelay))
        }
        return readout
    }

    @Test func relocationArrivingAfterTurnEndedWithinTheWindowCounts() {
        let tracker = makeTracker()
        #expect(read(tracker, pages: 8, landingDelay: 0.3) != nil)
    }

    @Test func relocationAfterTheWindowIsAJumpAndNeverCounts() {
        let tracker = makeTracker()
        let late = ReadingSpeedTracker.turnLandingWindow + 0.5
        #expect(read(tracker, pages: 8, landingDelay: late) == nil)
    }

    @Test func failedTurnDoesNotMarkTheNextRelocationAsATurn() {
        let tracker = makeTracker()
        _ = tracker.relocated(progress: 0, now: t0)
        for i in 1...8 {
            let at = t0.addingTimeInterval(Double(i) * 10)
            tracker.turnStarted()
            tracker.turnEnded(turned: false, now: at)
            _ = tracker.relocated(progress: Double(i) / 100, now: at.addingTimeInterval(0.3))
        }
        #expect(tracker.readout(progress: 0.08) == nil)
    }

    @Test func aTurnMarkIsConsumedByTheFirstRelocation() {
        let tracker = makeTracker()
        _ = tracker.relocated(progress: 0, now: t0)
        tracker.turnStarted()
        tracker.turnEnded(turned: true, now: t0.addingTimeInterval(10))
        _ = tracker.relocated(progress: 0.01, now: t0.addingTimeInterval(10.3))
        // A later jump inside the window must not ride the old mark.
        _ = tracker.relocated(progress: 0.5, now: t0.addingTimeInterval(10.8))
        #expect(tracker.readout(progress: 0.5) == nil)
    }

    @Test func disabledTrackerIgnoresEverything() {
        let tracker = makeTracker()
        tracker.setEnabled(false)
        #expect(read(tracker, pages: 8, landingDelay: 0.3) == nil)
    }
}
