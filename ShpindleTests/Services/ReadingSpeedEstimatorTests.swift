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
        var e = ReadingSpeedEstimator(global: nil, book: nil)
        let end = Self.read(&e, pages: 12, every: 60)  // 1 500 chars / min
        // The measured pace is the page speed; the figure's pace is within 1 %
        // (task 0243: it is scaled down by the pages' spread).
        #expect(abs(try #require(e.book?.charsPerMinute) - 1_500) < 1)
        let speed = try #require(e.charsPerMinute)
        #expect(abs(speed - 1_500) / 1_500 < 0.01)
        let left = try #require(e.timeLeft(progress: end, bookChars: Self.book))
        // (1 - progress) * 600 000 / speed minutes
        #expect(abs(left - (1 - end) * Self.book / speed * 60) < 1)
    }

    @Test func idleGapIsIgnored() throws {
        var e = ReadingSpeedEstimator(global: nil, book: nil)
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
        var e = ReadingSpeedEstimator(global: nil, book: nil)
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
        #expect(abs(try #require(e.charsPerMinute) - before) / before < 0.005)
    }

    @Test func hugeForwardDeltaOnATurnIsIgnored() {
        var e = ReadingSpeedEstimator(global: nil, book: nil)
        Self.read(&e, pages: 6, every: 60)
        let samples = e.samples
        e.observe(progress: 0.9, at: Self.t0 + 6 * 60 + 60, bookChars: Self.book, isPageTurn: true)
        #expect(e.samples == samples)
    }

    @Test func backwardMovesAndSkimsAreIgnored() throws {
        var e = ReadingSpeedEstimator(global: nil, book: nil)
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
        var e = ReadingSpeedEstimator(global: nil, book: nil)
        var p = 0.1
        e.observe(progress: p, at: Self.t0, bookChars: Self.book, isPageTurn: true)
        // Same position reported again 40 s in (not a turn).
        e.observe(progress: p, at: Self.t0 + 40, bookChars: Self.book, isPageTurn: false)
        p += Self.page
        e.observe(progress: p, at: Self.t0 + 60, bookChars: Self.book, isPageTurn: true)
        #expect(abs(try #require(e.book?.charsPerMinute) - 1_500) < 1)
    }

    @Test func interruptDropsTheAnchor() {
        var e = ReadingSpeedEstimator(global: nil, book: nil)
        var p = Self.read(&e, pages: 6, every: 60)
        let samples = e.samples
        e.interrupt()  // app went to background
        p += Self.page
        e.observe(progress: p, at: Self.t0 + 6 * 60 + 60, bookChars: Self.book, isPageTurn: true)
        #expect(e.samples == samples)
    }

    @Test func coldStartShowsNothingUntilEnoughData() throws {
        var e = ReadingSpeedEstimator(global: nil, book: nil)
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
        var e = ReadingSpeedEstimator(global: nil, book: nil)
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
        var e = ReadingSpeedEstimator(global: nil, book: nil)
        e.observe(progress: 0.1, at: Self.t0, bookChars: 0, isPageTurn: false)
        let outcome = e.observe(
            progress: 0.1 + Self.page, at: Self.t0 + 60, bookChars: Self.book, isPageTurn: true)
        #expect(outcome == .sampled)
        #expect(e.samples == 1)
    }

    @Test func rejectedTurnsSayWhy() {
        var e = ReadingSpeedEstimator(global: nil, book: nil)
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
        let e = ReadingSpeedEstimator(global: StoredReadingSpeed(charsPerMinute: 1_500, samples: 50), book: nil)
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

    @Test func nothingStoredMeansNoPace() {
        let store = Self.makeStore()
        #expect(store.global() == nil)
        #expect(store.book("a") == nil)
    }

    @Test func perBookAndGlobalPacesArePersistedAndRestored() {
        let store = Self.makeStore()
        let a = StoredReadingSpeed(charsPerMinute: 1_200, samples: 9, spread: 0.2)
        let b = StoredReadingSpeed(charsPerMinute: 2_000, samples: 9, spread: 0.4)
        let g = StoredReadingSpeed(charsPerMinute: 1_600, samples: 18, spread: 0.3)
        store.save(global: g, book: a, forBook: "a")
        store.save(global: g, book: b, forBook: "b")
        #expect(store.book("a") == a)
        #expect(store.book("b") == b)
        #expect(store.global() == g)
        #expect(store.book("never-read") == nil)
    }

    @Test func newBookStartsFromTheGlobalPace() throws {
        let store = Self.makeStore()
        store.save(global: StoredReadingSpeed(charsPerMinute: 1_200, samples: 20), book: nil, forBook: "a")
        let e = ReadingSpeedEstimator(global: store.global(), book: store.book("fresh"))
        // A fresh book shows an estimate straight away, at about the global pace.
        let speed = try #require(e.trustedSpeed)
        #expect(speed > 1_100 && speed <= 1_200)
        #expect(e.timeLeft(progress: 0.0, bookChars: 600_000) != nil)
    }

    @Test func corruptOrImplausibleValuesAreDropped() {
        let suite = "ReadingSpeedStoreTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(Data("not json".utf8), forKey: "readerSpeed.book.a")
        let store = ReadingSpeedStore(defaults: defaults)
        #expect(store.book("a") == nil)
        store.save(global: StoredReadingSpeed(charsPerMinute: .nan, samples: 5), book: nil, forBook: "a")
        store.save(global: nil, book: StoredReadingSpeed(charsPerMinute: 1_000, samples: 5, spread: .infinity),
                   forBook: "a")
        #expect(store.global() == nil)
        #expect(store.book("a") == nil)
        defaults.set(Data(repeating: 0x20, count: 4_096), forKey: ReadingSpeedStore.globalKey)
        #expect(store.global() == nil)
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
        store.save(global: StoredReadingSpeed(charsPerMinute: 1_500, samples: 2),
                   book: StoredReadingSpeed(charsPerMinute: 1_500, samples: 2), forBook: "other")
        let tracker = ReadingSpeedTracker()
        tracker.configure(bookKey: "book", store: store)
        tracker.setBookPositions(100)
        tracker.setEnabled(true)
        #expect(tracker.relocated(progress: 0, now: t0)?.isEstimating == false)
    }

    /// Task 0243: the figure follows the estimate on every page, counting
    /// down at once, and a slow page does not push it up.
    @Test func figureCountsDownAndHoldsASmallRise() throws {
        let tracker = ReadingSpeedTracker()
        let defaults = UserDefaults(suiteName: "RST-\(UUID().uuidString)")!
        tracker.configure(bookKey: "book", store: ReadingSpeedStore(defaults: defaults))
        tracker.setBookPositions(1_000)  // 1 024 000 chars
        tracker.setEnabled(true)
        let page = 0.001  // 1 024 chars
        var clock = t0
        _ = tracker.relocated(progress: 0.5, now: clock)
        var shown: [Int] = []
        for i in 1...12 {
            clock += 40
            let r = try #require(turn(tracker, to: 0.5 + Double(i) * page, at: clock))
            if i >= 2 { shown.append(minutes(r)) }
        }
        // Steady pages: the figure never goes up.
        #expect(zip(shown, shown.dropFirst()).allSatisfy { $0 >= $1 })
        let before = shown.last ?? 0
        // One page much slower (but not idle) nudges the pace; the figure does not rise.
        clock += 100
        let slow = try #require(turn(tracker, to: 0.5 + 13 * page, at: clock))
        #expect(minutes(slow) <= before)
    }

    private func minutes(_ r: TimeLeftReadout) -> Int {
        // "6h 40m left" -> 400
        let parts = r.compact.replacingOccurrences(of: " left", with: "").split(separator: " ")
        return parts.reduce(0) { total, part in
            if part.hasSuffix("h") { return total + (Int(part.dropLast()) ?? 0) * 60 }
            return total + (Int(part.dropLast()) ?? 0)
        }
    }

    /// PR124 review: Readium can report the page again with no turn mark. The
    /// figure must not move for it.
    @Test func duplicateRelocationKeepsTheFigure() throws {
        let tracker = makeTracker()  // 102 400 chars; a page here is 1 024 chars
        _ = tracker.relocated(progress: 0, now: t0)
        _ = turn(tracker, to: 0.01, at: t0.addingTimeInterval(60))
        let held = try #require(turn(tracker, to: 0.02, at: t0.addingTimeInterval(120)))
        #expect(!held.isEstimating)
        #expect(tracker.relocated(progress: 0.02, now: t0.addingTimeInterval(200)) == held)
    }

    /// Task 0243: every accepted page saves both paces, so the next book (or
    /// the next launch) starts from them.
    @Test func pagesSaveTheBookAndGlobalPaces() throws {
        let defaults = UserDefaults(suiteName: "RST-\(UUID().uuidString)")!
        let store = ReadingSpeedStore(defaults: defaults)
        let tracker = ReadingSpeedTracker()
        tracker.configure(bookKey: "book", store: store)
        tracker.setBookPositions(100)
        tracker.setEnabled(true)
        _ = tracker.relocated(progress: 0, now: t0)
        for i in 1...5 { _ = turn(tracker, to: Double(i) / 100, at: t0.addingTimeInterval(Double(i) * 60)) }
        // 1 024 chars a minute (the first page has the 0.3 s landing on top).
        let book = try #require(store.book("book"))
        let global = try #require(store.global())
        #expect(book.samples == 5 && global.samples == 5)
        #expect(abs(book.charsPerMinute - 1_024) < 5)
        // A tracker on another book starts with a figure.
        let other = ReadingSpeedTracker()
        other.configure(bookKey: "other", store: store)
        other.setBookPositions(100)
        other.setEnabled(true)
        #expect(other.relocated(progress: 0, now: t0)?.isEstimating == false)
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
