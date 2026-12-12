// Purpose: Task 0108 — "time left in book". Estimates this reader's speed in
// characters per minute from their own page turns, smooths it (EWMA), and
// turns it into a time-left figure. Pure value logic; the host feeds it page
// relocations and says whether each was a real page turn.
//
// Heuristic (constants below): only a forward page turn made 2…180 s after the
// previous page counts. Jumps (TOC, links, slider, search, position offers),
// backward moves, skims, idle gaps and background time are dropped. Until
// `minSamples` samples exist (this session's turns, or a stored speed), no
// figure is shown. Task 0120: two samples, not five.
//
// @coordinates-with: ReadingSpeedStore.swift, ReadingSpeedTracker.swift,
//   ReaderBottomChrome.swift

import Foundation

/// A persisted speed with how much evidence is behind it.
struct StoredReadingSpeed: Codable, Equatable, Sendable {
    var charsPerMinute: Double
    var samples: Int
}

struct ReadingSpeedEstimator: Equatable, Sendable {
    /// EWMA weight of a new sample.
    static let alpha = 0.2
    /// A page shown for less than this is a skim.
    static let minPageSeconds = 2.0
    /// A page shown for longer than this is an idle gap.
    static let maxPageSeconds = 180.0
    /// One page turn never spans more than this many characters.
    static let maxTurnChars = 8_000.0
    /// Plausible speeds; anything outside is noise.
    static let speedRange = 50.0...15_000.0
    /// Samples needed before a figure is shown (task 0120: two page turns).
    static let minSamples = 2
    /// Cap so old evidence never dominates a seed.
    static let maxSamples = 1_000

    private struct Anchor: Equatable, Sendable {
        let progress: Double
        let time: Date
    }

    private(set) var charsPerMinute: Double?
    private(set) var samples: Int
    private var anchor: Anchor?

    init(seed: StoredReadingSpeed?) {
        if let seed, seed.charsPerMinute.isFinite, Self.speedRange.contains(seed.charsPerMinute) {
            charsPerMinute = seed.charsPerMinute
            samples = min(max(seed.samples, 0), Self.maxSamples)
        } else {
            charsPerMinute = nil
            samples = 0
        }
    }

    var stored: StoredReadingSpeed? {
        charsPerMinute.map { StoredReadingSpeed(charsPerMinute: $0, samples: samples) }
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
        guard seconds >= Self.minPageSeconds else { return .tooFast }
        guard seconds <= Self.maxPageSeconds else { return .tooSlow }
        let sample = chars / (seconds / 60)
        guard Self.speedRange.contains(sample) else { return .implausibleSpeed }
        if let current = charsPerMinute {
            charsPerMinute = current * (1 - Self.alpha) + sample * Self.alpha
        } else {
            charsPerMinute = sample
        }
        samples = min(samples + 1, Self.maxSamples)
        return .sampled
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

/// "2h 10m left" / "2 hours 10 minutes left in book".
enum TimeLeftFormatter {
    private static func parts(_ seconds: Double) -> (hours: Int, minutes: Int) {
        let total = max(1, Int((max(seconds, 0) / 60).rounded()))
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
