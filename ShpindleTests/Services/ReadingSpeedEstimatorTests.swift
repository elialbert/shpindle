// Purpose: Task 0108 — the "time left in book" speed estimator and its store.
// Pins which page turns count, what is ignored, the cold start, persistence
// and the label format.

import Foundation
import Testing
@testable import Shpindle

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

    /// Task 0120: a figure after two page turns, not five.
    @Test func figureAppearsAfterTwoTurns() {
        var e = ReadingSpeedEstimator(seed: nil)
        var p = 0.1
        e.observe(progress: p, at: Self.t0, bookChars: Self.book, isPageTurn: false)
        p += Self.page
        e.observe(progress: p, at: Self.t0 + 60, bookChars: Self.book, isPageTurn: true)
        #expect(e.timeLeft(progress: p, bookChars: Self.book) == nil)
        p += Self.page
        e.observe(progress: p, at: Self.t0 + 120, bookChars: Self.book, isPageTurn: true)
        #expect(e.timeLeft(progress: p, bookChars: Self.book) != nil)
    }

    /// Task 0120 root cause: the book length arrives after the opening
    /// relocation. That relocation must still start the clock, or the first
    /// turn is spent only anchoring.
    @Test func pageShownBeforeTheBookLengthIsKnownStillAnchors() {
        var e = ReadingSpeedEstimator(seed: nil)
        e.observe(progress: 0.1, at: Self.t0, bookChars: 0, isPageTurn: false)
        let outcome = e.observe(
            progress: 0.1 + Self.page, at: Self.t0 + 60, bookChars: Self.book, isPageTurn: true)
        #expect(outcome == .sampled)
        #expect(e.samples == 1)
    }

    @Test func rejectedTurnsSayWhy() {
        var e = ReadingSpeedEstimator(seed: nil)
        #expect(e.observe(progress: 0.1, at: Self.t0, bookChars: Self.book, isPageTurn: true) == .noAnchor)
        #expect(e.observe(progress: 0.1 + Self.page, at: Self.t0 + 1, bookChars: Self.book,
                          isPageTurn: true) == .tooFast)
        #expect(e.observe(progress: 0.1, at: Self.t0 + 60, bookChars: Self.book,
                          isPageTurn: true) == .notForward)
        #expect(e.observe(progress: 0.2, at: Self.t0 + 70, bookChars: Self.book,
                          isPageTurn: false) == .notATurn)
        #expect(e.observe(progress: 0.2 + Self.page, at: Self.t0 + 500, bookChars: Self.book,
                          isPageTurn: true) == .tooSlow)
        #expect(e.observe(progress: 0.5, at: Self.t0 + 560, bookChars: Self.book,
                          isPageTurn: true) == .tooFar)
        #expect(e.observe(progress: 0.6, at: Self.t0 + 600, bookChars: 0,
                          isPageTurn: true) == .noBookLength)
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

    private func global(_ store: ReadingSpeedStore) throws -> Double {
        try #require(store.seed(forBook: "never-read")).charsPerMinute
    }

    /// Task 0114: a session blends into the global default once, however many
    /// pages it counts, so one long session cannot swamp it.
    @Test func oneSessionBlendsIntoTheGlobalOnce() throws {
        let store = Self.makeStore()
        store.save(StoredReadingSpeed(charsPerMinute: 1_000, samples: 20), forBook: "a")
        let session = store.beginSession()
        for _ in 0..<50 {
            store.save(StoredReadingSpeed(charsPerMinute: 2_000, samples: 40), forBook: "b", session: session)
        }
        #expect(abs(try global(store) - 1_100) < 0.001)  // 0.9 × 1 000 + 0.1 × 2 000
        #expect(store.seed(forBook: "b")?.charsPerMinute == 2_000)  // the book keeps its own
    }

    /// Within a session the book's latest speed is what blends in.
    @Test func sessionBlendsTheLatestBookSpeed() throws {
        let store = Self.makeStore()
        store.save(StoredReadingSpeed(charsPerMinute: 1_000, samples: 20), forBook: "a")
        let session = store.beginSession()
        store.save(StoredReadingSpeed(charsPerMinute: 2_000, samples: 21), forBook: "b", session: session)
        store.save(StoredReadingSpeed(charsPerMinute: 3_000, samples: 22), forBook: "b", session: session)
        #expect(abs(try global(store) - 1_200) < 0.001)
    }

    /// Each session counts once: two sessions blend twice.
    @Test func eachSessionBlendsOnce() throws {
        let store = Self.makeStore()
        store.save(StoredReadingSpeed(charsPerMinute: 1_000, samples: 20), forBook: "a")
        for _ in 0..<2 {
            let session = store.beginSession()
            for _ in 0..<10 {
                store.save(StoredReadingSpeed(charsPerMinute: 2_000, samples: 30), forBook: "b", session: session)
            }
        }
        #expect(abs(try global(store) - 1_190) < 0.001)  // 1 100, then 0.9 × 1 100 + 200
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

/// Task 0120 root cause: the readout was gated on the stored EPUB layout
/// being `.paged`. Nothing writes that on a phone that never picked a layout
/// (the default is `.scroll`, and prefs sync can bring "scrolled"), while EPUB
/// always renders paged. The settings panel offers the toggle for every EPUB,
/// so the setting was on and the reader computed nothing.
@MainActor
@Suite("TimeLeftGate")
struct TimeLeftGateTests {
    private func freshStore() -> ReaderSettingsStore {
        let suite = "TimeLeftGate-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return ReaderSettingsStore(defaults: defaults)
    }

    @Test func epubWithTheSettingOnIsActiveOnAPhoneThatNeverPickedALayout() {
        let store = freshStore()
        store.showTimeLeft = true
        #expect(store.epubLayout == .scroll)  // what such a phone has stored
        #expect(TimeLeftGate.isActive(
            showTimeLeft: store.showTimeLeft, layout: store.epubLayout, format: .epub))
        // The panel shows the toggle for this book, so the reader must agree.
        #expect(ReaderSettingsPanel.isPagedLayout(store.epubLayout, for: .epub))
    }

    @Test func epubIsActiveWhateverLayoutPrefsSyncStored() {
        for layout in EPUBLayoutPreference.allCases {
            #expect(TimeLeftGate.isActive(showTimeLeft: true, layout: layout, format: .epub))
        }
    }

    @Test func settingOffIsNeverActive() {
        for layout in EPUBLayoutPreference.allCases {
            #expect(!TimeLeftGate.isActive(showTimeLeft: false, layout: layout, format: .epub))
        }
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
        #expect(read(tracker, pages: 8, landingDelay: late) == .estimating)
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
        #expect(tracker.readout(progress: 0.08) == .estimating)
    }

    @Test func aTurnMarkIsConsumedByTheFirstRelocation() {
        let tracker = makeTracker()
        _ = tracker.relocated(progress: 0, now: t0)
        tracker.turnStarted()
        tracker.turnEnded(turned: true, now: t0.addingTimeInterval(10))
        _ = tracker.relocated(progress: 0.01, now: t0.addingTimeInterval(10.3))
        // A later jump inside the window must not ride the old mark.
        _ = tracker.relocated(progress: 0.5, now: t0.addingTimeInterval(10.8))
        #expect(tracker.readout(progress: 0.5) == .estimating)
    }

    @Test func disabledTrackerIgnoresEverything() {
        let tracker = makeTracker()
        tracker.setEnabled(false)
        #expect(read(tracker, pages: 8, landingDelay: 0.3) == nil)
        #expect(tracker.readout(progress: 0.1) == nil)
    }

    // MARK: Task 0120

    /// One turn: `seconds` on the page, then Readium lands 0.3 s after the call.
    private func turn(
        _ tracker: ReadingSpeedTracker, to progress: Double, at time: Date
    ) -> TimeLeftReadout? {
        tracker.turnStarted()
        tracker.turnEnded(turned: true, now: time)
        return tracker.relocated(progress: progress, now: time.addingTimeInterval(0.3))
    }

    @Test func estimatingUntilTwoTurnsThenAFigure() throws {
        let tracker = makeTracker()
        #expect(tracker.relocated(progress: 0, now: t0) == .estimating)
        #expect(turn(tracker, to: 0.01, at: t0.addingTimeInterval(10)) == .estimating)
        let figure = try #require(turn(tracker, to: 0.02, at: t0.addingTimeInterval(20)))
        #expect(!figure.isEstimating)
        #expect(figure.compact.hasSuffix("left"))
    }

    @Test func estimatingStateReadsAsDesigned() {
        #expect(TimeLeftReadout.estimating.compact == "Estimating pace…")
        #expect(TimeLeftReadout.estimating.spoken == "Estimating reading pace")
        #expect(TimeLeftReadout.estimating.isEstimating)
    }

    /// Opening a book: Readium reports the first page before the book length
    /// (positions) has loaded. Two turns later there is still a figure.
    @Test func openingPageBeforeBookLengthStillCountsTowardTwoTurns() {
        let tracker = ReadingSpeedTracker()
        let defaults = UserDefaults(suiteName: "RST-\(UUID().uuidString)")!
        tracker.configure(bookKey: "book", store: ReadingSpeedStore(defaults: defaults))
        tracker.setEnabled(true)
        #expect(tracker.relocated(progress: 0, now: t0) == .estimating)
        tracker.setBookPositions(100)
        _ = turn(tracker, to: 0.01, at: t0.addingTimeInterval(10))
        let figure = turn(tracker, to: 0.02, at: t0.addingTimeInterval(20))
        #expect(figure?.isEstimating == false)
    }

    @Test func storedSpeedShowsAFigureStraightAway() {
        let defaults = UserDefaults(suiteName: "RST-\(UUID().uuidString)")!
        let store = ReadingSpeedStore(defaults: defaults)
        store.save(StoredReadingSpeed(charsPerMinute: 1_500, samples: 2), forBook: "other")
        let tracker = ReadingSpeedTracker()
        tracker.configure(bookKey: "book", store: store)
        tracker.setBookPositions(100)
        tracker.setEnabled(true)
        #expect(tracker.relocated(progress: 0, now: t0)?.isEstimating == false)
    }

    /// Task 0114: a long session in one book (fast reader, slow global)
    /// moves the global default by one blend step, not toward the book.
    @Test func longSessionMovesTheGlobalDefaultOnce() throws {
        let defaults = UserDefaults(suiteName: "RST-\(UUID().uuidString)")!
        let store = ReadingSpeedStore(defaults: defaults)
        store.save(StoredReadingSpeed(charsPerMinute: 1_000, samples: 20), forBook: "other")
        func session(_ key: String) throws -> Double {
            let tracker = ReadingSpeedTracker()
            tracker.configure(bookKey: key, store: store)
            tracker.setBookPositions(10_000)
            tracker.setEnabled(true)
            let page = 0.0001  // 1 024 chars per 10 s: 6 144 per minute
            _ = tracker.relocated(progress: 0.1, now: t0)
            for i in 1...40 {
                _ = turn(tracker, to: 0.1 + Double(i) * page, at: t0.addingTimeInterval(Double(i) * 10))
            }
            return try #require(store.seed(forBook: key)).charsPerMinute
        }
        let book = try session("book")
        #expect(book > 6_000)  // the book itself converged
        let global = try #require(store.seed(forBook: "never-read")).charsPerMinute
        #expect(abs(global - (0.9 * 1_000 + 0.1 * book)) < 0.001)
        // A second session (reopening the book) blends once more.
        let again = try session("book")
        let second = try #require(store.seed(forBook: "never-read")).charsPerMinute
        #expect(abs(second - (0.9 * global + 0.1 * again)) < 0.001)
    }

    /// The figure is recomputed after every second accepted sample, not on
    /// every page, so it does not jitter.
    @Test func figureRefreshesEverySecondSample() throws {
        let tracker = ReadingSpeedTracker()
        let defaults = UserDefaults(suiteName: "RST-\(UUID().uuidString)")!
        tracker.configure(bookKey: "book", store: ReadingSpeedStore(defaults: defaults))
        tracker.setBookPositions(10_000)  // long book: minutes, not seconds, left
        tracker.setEnabled(true)
        let page = 0.0001  // 1 024 chars
        _ = tracker.relocated(progress: 0.1, now: t0)
        _ = turn(tracker, to: 0.1 + page, at: t0.addingTimeInterval(10))
        let first = try #require(turn(tracker, to: 0.1 + 2 * page, at: t0.addingTimeInterval(20)))
        #expect(!first.isEstimating)
        // Much slower now: the next page alone does not move the figure.
        let third = turn(tracker, to: 0.1 + 3 * page, at: t0.addingTimeInterval(80))
        #expect(third == first)
        // The second sample since the last refresh does.
        let fourth = try #require(turn(tracker, to: 0.1 + 4 * page, at: t0.addingTimeInterval(140)))
        #expect(fourth != first)
        // And a page after that holds again.
        let fifth = turn(tracker, to: 0.1 + 5 * page, at: t0.addingTimeInterval(200))
        #expect(fifth == fourth)
    }

    /// PR124 review: Readium can report the page again with no turn mark. The
    /// held figure must survive it until the next refresh is due.
    @Test func duplicateRelocationKeepsTheHeldFigure() throws {
        let tracker = makeTracker()  // 102 400 chars; a page here is 1 024 chars
        _ = tracker.relocated(progress: 0, now: t0)
        // One page a minute: each page is one minute of the figure.
        _ = turn(tracker, to: 0.01, at: t0.addingTimeInterval(60))
        let held = try #require(turn(tracker, to: 0.02, at: t0.addingTimeInterval(120)))
        #expect(!held.isEstimating)
        #expect(turn(tracker, to: 0.03, at: t0.addingTimeInterval(180)) == held)
        // Same page reported again, no turn in flight.
        #expect(tracker.relocated(progress: 0.03, now: t0.addingTimeInterval(200)) == held)
        // The second sample since the refresh moves it.
        let next = try #require(turn(tracker, to: 0.04, at: t0.addingTimeInterval(240)))
        #expect(next != held)
    }

    @Test func aJumpUpdatesTheFigureAtOnce() throws {
        let tracker = makeTracker()
        _ = tracker.relocated(progress: 0, now: t0)
        _ = turn(tracker, to: 0.01, at: t0.addingTimeInterval(10))
        let before = try #require(turn(tracker, to: 0.02, at: t0.addingTimeInterval(20)))
        let after = try #require(tracker.relocated(progress: 0.5, now: t0.addingTimeInterval(30)))
        #expect(!after.isEstimating)
        #expect(after != before)
    }
}
