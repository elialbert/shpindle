// Purpose: Task 0108 — "time left in book". Estimates this reader's speed in
// characters per minute from their own page turns and turns it into a
// time-left figure. Pure value logic; the host feeds it page relocations and
// says whether each was a real page turn.
//
// Task 0243 (design and replay scores: docs/subsystems/reading-time-estimate.md):
// - Two paces, both in log(chars per minute): the reader's global pace and
//   this book's pace. The figure uses the book's pace shrunk toward the
//   global one (`Tuning.priorPages` pseudo-pages of weight), so a new book
//   starts from the reader's speed and moves to its own as pages accrue.
// - Each pace is a running mean of log speeds until `window` samples, then an
//   exponential average with weight 1/window (a half-life of about 0.7 window
//   pages). Each sample's residual is clipped at `clipSpreads` typical
//   deviations (a Huber step), so one slow or fast page moves it little.
// - The idle cut follows the reader: a page counts while it took at most
//   `idleFactor` times the expected time for its characters (bounded by
//   `idleFloor…idleCeiling`), instead of a fixed 180 s once a pace exists.
// - All state is a few numbers: O(1) per page turn, bounded storage.
//
// Gates kept from 0108/0120: only a forward page turn counts. Jumps (TOC,
// links, slider, search, position offers), backward moves, skims (< 2 s),
// idle gaps and background time are dropped. Until `minSamples` samples exist
// (this session's turns, or a stored pace), no figure is shown.
//
// @coordinates-with: ReadingSpeedStore.swift, ReadingSpeedTracker.swift,
//   ReaderBottomChrome.swift, ShpindleTests/Services/ReadingTimeReplay.swift

import Foundation

/// A persisted pace with how much evidence is behind it. Task 0243 adds
/// `spread`; a value stored before it decodes with `spread == nil` and gets
/// the default, so stored history carries over unchanged.
struct StoredReadingSpeed: Codable, Equatable, Sendable {
    var charsPerMinute: Double
    var samples: Int
    /// Task 0243: the typical |ln(page speed / pace)| of this reader's pages.
    var spread: Double?

    init(charsPerMinute: Double, samples: Int, spread: Double? = nil) {
        self.charsPerMinute = charsPerMinute
        self.samples = samples
        self.spread = spread
    }
}

struct ReadingSpeedEstimator: Equatable, Sendable {
    /// Task 0243: the knobs the replay harness tunes and ablates. Production
    /// uses `standard`; the other switches exist so the harness can score
    /// each idea on its own.
    struct Tuning: Equatable, Sendable {
        /// Book pace: running mean up to this many samples, then EWMA 1/window.
        var bookWindow = 120
        /// Global pace: the same, slower, across all books.
        var globalWindow = 360
        /// Shrinkage: weight (in pages) of the global pace in the book's figure.
        var priorPages = 20.0
        /// Huber clip of each residual, in spreads. 0 turns clipping off.
        var clipSpreads = 1.5
        /// Idle cut: a page may take this many times its expected time.
        var idleFactor = 4.0
        var idleFloor = 60.0
        var idleCeiling = 600.0
        /// Time is chars over the harmonic, not the geometric, mean speed:
        /// scale the pace by exp(-variance / 2) (log-normal pages). 0 = off.
        var meanTimeCorrection = 1.0
        /// Ablations for the harness.
        var shrink = true
        var adaptiveIdle = true

        static let standard = Tuning()
    }

    /// A page shown for less than this is a skim.
    static let minPageSeconds = 2.0
    /// The idle cut while there is no pace yet (the 0108 fixed cut).
    static let maxPageSeconds = 180.0
    /// One page turn never spans more than this many characters.
    static let maxTurnChars = 8_000.0
    /// Plausible speeds; anything outside is noise.
    static let speedRange = 50.0...15_000.0
    /// Samples needed before a figure is shown (task 0120: two page turns).
    static let minSamples = 2
    /// Spread of a pace that has none yet (about ±35 % a page).
    static let defaultSpread = 0.3
    static let spreadRange = 0.05...1.0
    /// Samples after which the spread is a plain EWMA.
    static let spreadWindow = 30
    /// Pseudo-samples behind the starting spread, so the first pages do not
    /// replace it outright.
    static let spreadPrior = 4

    private struct Anchor: Equatable, Sendable {
        let progress: Double
        let time: Date
    }

    /// The last page turn that reached the speed gates, for the `TimeLeft` log.
    struct Sample: Equatable, Sendable {
        let seconds: Double
        let chars: Double
        let idleCut: Double
        let charsPerMinute: Double
    }

    let tuning: Tuning
    private(set) var global: StoredReadingSpeed?
    private(set) var book: StoredReadingSpeed?
    private(set) var lastSample: Sample?
    private var anchor: Anchor?

    init(global: StoredReadingSpeed?, book: StoredReadingSpeed?, tuning: Tuning = .standard) {
        self.tuning = tuning
        self.global = Self.sanitized(global, window: tuning.globalWindow)
        self.book = Self.sanitized(book, window: tuning.bookWindow)
    }

    /// Drops implausible values and caps old evidence at the window, so a
    /// 0108 value with 1 000 samples follows new pages at the window's rate.
    private static func sanitized(_ value: StoredReadingSpeed?, window: Int) -> StoredReadingSpeed? {
        guard let value, value.charsPerMinute.isFinite, speedRange.contains(value.charsPerMinute),
              value.samples > 0 else { return nil }
        let spread = value.spread.flatMap { $0.isFinite ? $0 : nil } ?? defaultSpread
        return StoredReadingSpeed(
            charsPerMinute: value.charsPerMinute, samples: min(value.samples, max(window, 1)),
            spread: min(max(spread, spreadRange.lowerBound), spreadRange.upperBound))
    }

    /// Evidence behind the figure: the larger of the two paces' sample counts.
    var samples: Int { max(global?.samples ?? 0, book?.samples ?? 0) }

    /// The book's pace shrunk toward the global one, in log(chars per minute).
    private var blendedLog: Double? {
        let g = global.map { log($0.charsPerMinute) }
        guard let book else { return g }
        let b = log(book.charsPerMinute)
        guard tuning.shrink, let g, let global else { return b }
        let prior = min(tuning.priorPages, Double(global.samples))
        let n = Double(book.samples)
        return (prior * g + n * b) / (prior + n)
    }

    /// The pace the figure uses (chars per minute), or nil with no evidence.
    /// The mean |log residual| times 1.25 estimates the log-normal sigma.
    var charsPerMinute: Double? {
        let sigma = 1.25 * spread
        return blendedLog.map { exp($0 - tuning.meanTimeCorrection * sigma * sigma / 2) }
    }

    private var spread: Double {
        if let book, book.samples >= 10 { return book.spread ?? Self.defaultSpread }
        return global?.spread ?? book?.spread ?? Self.defaultSpread
    }

    /// Seconds a page of `chars` may take before it counts as an idle gap.
    func idleCut(chars: Double) -> Double {
        guard tuning.adaptiveIdle, let speed = trustedSpeed else { return Self.maxPageSeconds }
        let expected = chars / speed * 60
        return min(max(expected * tuning.idleFactor, tuning.idleFloor), tuning.idleCeiling)
    }

    /// What `observe` made of a page. Only `.sampled` changed the speed.
    enum Outcome: String, Equatable, Sendable {
        case sampled, invalidProgress, notATurn, noAnchor, noBookLength
        case notForward, tooFar, tooFast, tooSlow, implausibleSpeed
    }

    /// Records the page now shown and says whether it produced a speed sample.
    @discardableResult
    mutating func observe(
        progress: Double, at now: Date, bookChars: Double, isPageTurn: Bool
    ) -> Outcome {
        lastSample = nil
        guard progress.isFinite else { return .invalidProgress }
        let progress = min(max(progress, 0), 1)
        let hasLength = bookChars.isFinite && bookChars > 0
        // Task 0120: the page still starts the clock while the book length is
        // unknown. Readium reports the opening page before positions load;
        // dropping it spent the first turn on anchoring.
        defer {
            // Re-reports of the same spot keep the original clock.
            let delta = abs((anchor?.progress ?? -1) - progress)
            let samePlace = hasLength ? delta * bookChars < 1 : delta < 1e-9
            if anchor != nil, !isPageTurn, samePlace {
                // keep
            } else {
                anchor = Anchor(progress: progress, time: now)
            }
        }
        guard isPageTurn else { return .notATurn }
        guard let anchor else { return .noAnchor }
        guard hasLength else { return .noBookLength }
        let seconds = now.timeIntervalSince(anchor.time)
        let chars = (progress - anchor.progress) * bookChars
        guard chars > 0 else { return .notForward }
        guard chars <= Self.maxTurnChars else { return .tooFar }
        let cut = idleCut(chars: chars)
        let sample = chars / (max(seconds, 0.001) / 60)
        lastSample = Sample(seconds: seconds, chars: chars, idleCut: cut, charsPerMinute: sample)
        guard seconds >= Self.minPageSeconds else { return .tooFast }
        guard seconds <= cut else { return .tooSlow }
        guard Self.speedRange.contains(sample) else { return .implausibleSpeed }
        learn(log(sample))
        return .sampled
    }

    /// Folds one page's log speed into both paces.
    private mutating func learn(_ s: Double) {
        let start = blendedLog
        let startSpread = spread
        global = updated(global, with: s, window: tuning.globalWindow, start: start, spread: startSpread)
        book = updated(book, with: s, window: tuning.bookWindow, start: start, spread: startSpread)
    }

    private func updated(
        _ pace: StoredReadingSpeed?, with s: Double, window: Int, start: Double?, spread startSpread: Double
    ) -> StoredReadingSpeed {
        let mu = pace.map { log($0.charsPerMinute) } ?? start ?? s
        let sigma = pace?.spread ?? startSpread
        let r = s - mu
        let n = min((pace?.samples ?? 0) + 1, max(window, 1))
        let limit = tuning.clipSpreads * sigma
        let step = tuning.clipSpreads > 0 ? min(max(r, -limit), limit) : r
        let newMu = mu + step / Double(n)
        let spreadWeight = Double(min(n + Self.spreadPrior, Self.spreadWindow))
        let newSigma = sigma + (min(abs(r), 3 * sigma) - sigma) / spreadWeight
        let speed = min(max(exp(newMu), Self.speedRange.lowerBound), Self.speedRange.upperBound)
        return StoredReadingSpeed(
            charsPerMinute: speed, samples: n,
            spread: min(max(newSigma, Self.spreadRange.lowerBound), Self.spreadRange.upperBound))
    }

    /// The reader left the page (background): the next page starts a new clock.
    mutating func interrupt() { anchor = nil }

    /// The speed once enough evidence is behind it, else nil.
    var trustedSpeed: Double? {
        guard samples >= Self.minSamples, let speed = charsPerMinute, speed > 0 else { return nil }
        return speed
    }

    /// Seconds to the end of the book, or nil until the speed is trustworthy.
    func timeLeft(progress: Double, bookChars: Double) -> TimeInterval? {
        trustedSpeed.flatMap { Self.timeLeft(progress: progress, bookChars: bookChars, speed: $0) }
    }

    /// Seconds to the end of the book at `speed` characters per minute.
    static func timeLeft(progress: Double, bookChars: Double, speed: Double) -> TimeInterval? {
        guard speed.isFinite, speed > 0, progress.isFinite, bookChars.isFinite, bookChars > 0
        else { return nil }
        let remaining = (1 - min(max(progress, 0), 1)) * bookChars
        return remaining / speed * 60
    }
}

/// Task 0243: what the reader is shown. While reading forward the figure
/// counts down: it takes every drop at once but holds a small rise (a slow
/// page) until the estimate is clearly above it. Jumps and reopenings show
/// the new figure straight away.
struct TimeLeftDisplay: Equatable, Sendable {
    /// A rise smaller than both of these is held while reading forward.
    static let riseFraction = 0.05
    static let riseSeconds = 120.0

    private(set) var seconds: TimeInterval?

    /// Shows `value` unless it is a small rise during forward reading.
    @discardableResult
    mutating func update(_ value: TimeInterval, holdRises: Bool) -> TimeInterval {
        if holdRises, let current = seconds, value > current,
           value - current <= max(Self.riseSeconds, current * Self.riseFraction) {
            return current
        }
        seconds = value
        return value
    }

    mutating func reset() { seconds = nil }
}

/// "2h 10m left" / "2 hours 10 minutes left in book". Task 0243: from 90
/// minutes up the figure moves in 5-minute steps, so it does not tick on
/// every page of a long book.
enum TimeLeftFormatter {
    static let coarseFromMinutes = 90
    static let coarseStepMinutes = 5

    /// Whole minutes as displayed (at least 1).
    static func displayedMinutes(_ seconds: Double) -> Int {
        let minutes = max(seconds, 0) / 60
        guard minutes >= Double(coarseFromMinutes) else { return max(1, Int(minutes.rounded())) }
        let step = Double(coarseStepMinutes)
        return Int((minutes / step).rounded()) * coarseStepMinutes
    }

    private static func parts(_ seconds: Double) -> (hours: Int, minutes: Int) {
        let total = displayedMinutes(seconds)
        return (total / 60, total % 60)
    }

    static func compact(seconds: Double) -> String {
        let (h, m) = parts(seconds)
        if h == 0 { return "\(m)m left" }
        return m == 0 ? "\(h)h left" : "\(h)h \(m)m left"
    }

    static func spoken(seconds: Double) -> String {
        let (h, m) = parts(seconds)
        let hours = h == 1 ? "1 hour" : "\(h) hours"
        let minutes = m == 1 ? "1 minute" : "\(m) minutes"
        if h == 0 { return "\(minutes) left in book" }
        return m == 0 ? "\(hours) left in book" : "\(hours) \(minutes) left in book"
    }
}
