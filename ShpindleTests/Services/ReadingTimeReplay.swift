// Purpose: Task 0243 — offline replay harness for the time-left estimator.
// Replays reading sessions (book, start, duration, start/end progression,
// pages) through a pace model, page turn by page turn, and scores it:
// - error: at each session start, predict (a) that session's time from its
//   pages, (b) the next ~20 pages' time, (c) the time to read the rest of the
//   book as far as the data goes ("time left" truncated to the record), and
//   report the median absolute % error against the real durations;
// - jumpiness: how the shown figure moves on each page turn beyond the honest
//   countdown (the page's own time), how often the label changes and how
//   often it goes up while reading forward.
// Sessions hold no per-page times, so each session is split into page turns:
// evenly, with log-normal jitter, or jitter plus injected idle/skim pages.
//
// Used by ReadingTimeReplayTests (synthetic fixture) and by
// scripts/reading-eval.sh, which compiles this file with the production
// estimator to score a real (never committed) session export.
//
// @coordinates-with: Shpindle/Services/ReadingSpeedEstimator.swift,
//   Shpindle/Services/ReadingSpeedTracker.swift (CurrentPaceModel mirrors its
//   relocation step), scripts/reading-eval.sh, docs/subsystems/reading-time-estimate.md

import Foundation
#if !READING_EVAL_SCRIPT
@testable import Shpindle
#endif

struct ReadingSessionRecord: Equatable, Sendable {
    let book: String
    let start: Date
    let duration: Double
    let startProgress: Double
    let endProgress: Double
    let pages: Double
}

enum ReadingSessionCSV {
    /// Parses `book,started_at,duration_s,start_progression,end_progression,pages`
    /// (header required, any column order). Bad rows are skipped.
    static func parse(_ text: String, maxRows: Int = 100_000) -> [ReadingSessionRecord] {
        var lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard !lines.isEmpty else { return [] }
        let header = lines.removeFirst().split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        func column(_ name: String) -> Int? { header.firstIndex(of: name) }
        guard let book = column("book"), let started = column("started_at"),
              let duration = column("duration_s"), let start = column("start_progression"),
              let end = column("end_progression"), let pages = column("pages") else { return [] }
        let width = max(book, started, duration, start, end, pages)
        return lines.prefix(maxRows).compactMap { line in
            let f = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard f.count > width, let date = parseDate(f[started]),
                  let d = Double(f[duration]), let s = Double(f[start]), let e = Double(f[end]),
                  let p = Double(f[pages]), d.isFinite, s.isFinite, e.isFinite, p.isFinite
            else { return nil }
            return ReadingSessionRecord(
                book: f[book], start: date, duration: d, startProgress: s, endProgress: e, pages: p)
        }.sorted { $0.start < $1.start }
    }

    /// "2026-12-13 17:54:24+00" (Postgres) or ISO 8601.
    static func parseDate(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: trimmed) { return date }
        guard trimmed.count >= 19 else { return nil }
        var stamp = trimmed.replacingOccurrences(of: " ", with: "T")
        if stamp.hasSuffix("+00") || stamp.hasSuffix("-00") { stamp = String(stamp.dropLast(3)) + "Z" }
        return iso.date(from: stamp)
    }
}

/// One way of turning page relocations into a shown figure.
protocol ReplayPaceModel {
    var name: String { get }
    mutating func open(book: String, bookChars: Double)
    /// Returns the seconds shown after this relocation, nil while estimating.
    mutating func relocate(progress: Double, at time: Date, isTurn: Bool) -> Double?
    mutating func close()
    /// The pace (chars/min) the figure would use if `book` were opened now.
    func predictedSpeed(book: String) -> Double?
}

/// The production estimator and display, as ReadingSpeedTracker drives them.
struct CurrentPaceModel: ReplayPaceModel {
    let name: String
    var tuning = ReadingSpeedEstimator.Tuning.standard
    var holdRises = true
    private var global: StoredReadingSpeed?
    private var books: [String: StoredReadingSpeed] = [:]
    private var estimator = ReadingSpeedEstimator(global: nil, book: nil)
    private var display = TimeLeftDisplay()
    private var book = ""
    private var bookChars = 0.0

    init(name: String, tuning: ReadingSpeedEstimator.Tuning = .standard, holdRises: Bool = true) {
        self.name = name
        self.tuning = tuning
        self.holdRises = holdRises
    }

    mutating func open(book: String, bookChars: Double) {
        self.book = book
        self.bookChars = bookChars
        estimator = ReadingSpeedEstimator(global: global, book: books[book], tuning: tuning)
        display.reset()
    }

    mutating func relocate(progress: Double, at time: Date, isTurn: Bool) -> Double? {
        let outcome = estimator.observe(progress: progress, at: time, bookChars: bookChars, isPageTurn: isTurn)
        if outcome == .sampled {
            global = estimator.global
            books[book] = estimator.book
        }
        guard let left = estimator.timeLeft(progress: progress, bookChars: bookChars) else { return nil }
        return display.update(left, holdRises: holdRises && isTurn)
    }

    mutating func close() { estimator.interrupt() }

    func predictedSpeed(book: String) -> Double? {
        ReadingSpeedEstimator(global: global, book: books[book], tuning: tuning).trustedSpeed
    }
}

/// The 0108/0114/0120 algorithm as it shipped before 0243: one EWMA (0.2) of
/// chars/min, fixed 2…180 s gates, per-book value seeded from the book or the
/// global default, global blended 0.1 toward the book once per session, and
/// the figure refreshed every second accepted sample.
struct LegacyPaceModel: ReplayPaceModel {
    let name = "legacy EWMA (0108)"
    private struct Pace { var cpm: Double; var samples: Int }
    private var books: [String: Pace] = [:]
    private var global: Pace?
    private var sessionGlobal: Pace??
    private var cpm: Double?
    private var samples = 0
    private var anchor: (progress: Double, time: Date)?
    private var shownSpeed: Double?
    private var sinceRefresh = 0
    private var shown: Double?
    private var book = ""
    private var bookChars = 0.0

    mutating func open(book: String, bookChars: Double) {
        self.book = book
        self.bookChars = bookChars
        let seed = books[book] ?? global
        cpm = seed?.cpm
        samples = min(seed?.samples ?? 0, 1_000)
        sessionGlobal = nil
        shownSpeed = samples >= 2 ? cpm : nil
        sinceRefresh = 0
        shown = nil
        anchor = nil
    }

    private mutating func observe(progress: Double, at time: Date, isTurn: Bool) -> Bool {
        defer { anchor = (progress, time) }
        guard isTurn, let anchor else { return false }
        let seconds = time.timeIntervalSince(anchor.time)
        let chars = (progress - anchor.progress) * bookChars
        guard chars > 0, chars <= 8_000, seconds >= 2, seconds <= 180 else { return false }
        let sample = chars / (seconds / 60)
        guard (50.0...15_000).contains(sample) else { return false }
        cpm = cpm.map { $0 * 0.8 + sample * 0.2 } ?? sample
        samples = min(samples + 1, 1_000)
        return true
    }

    mutating func relocate(progress: Double, at time: Date, isTurn: Bool) -> Double? {
        var refreshed = false
        if observe(progress: progress, at: time, isTurn: isTurn), let cpm {
            let value = Pace(cpm: cpm, samples: samples)
            books[book] = value
            if sessionGlobal == nil { sessionGlobal = .some(global) }
            if case .some(.some(let start)) = sessionGlobal {
                global = Pace(cpm: start.cpm * 0.9 + cpm * 0.1, samples: max(start.samples, samples))
            } else {
                global = value
            }
            sinceRefresh += 1
            if (shownSpeed == nil || sinceRefresh >= 2), samples >= 2 {
                shownSpeed = cpm
                sinceRefresh = 0
                refreshed = true
            }
        }
        if !refreshed, isTurn, let shown { return shown }
        shown = shownSpeed.map { (1 - progress) * bookChars / $0 * 60 }
        return shown
    }

    mutating func close() { anchor = nil }

    func predictedSpeed(book: String) -> Double? {
        let seed = books[book] ?? global
        guard let seed, seed.samples >= 2 else { return nil }
        return seed.cpm
    }
}

enum ReadingTimeReplay {
    /// A tiny made-up session record for tests and the script's default run:
    /// two books read at about 1.6 and 1.1 pages a minute, with two idle
    /// sessions (no pages) and two sessions with a long pause in them.
    static let syntheticFixture = """
        book,started_at,duration_s,start_progression,end_progression,pages
        synth-a,2026-01-05 20:00:00+00,420,0.100000,0.110650,10.65
        synth-a,2026-01-06 01:40:20+00,240,0.110650,0.116450,5.8
        synth-a,2026-01-06 01:44:50+00,240,0.116450,0.124140,7.69
        synth-a,2026-01-06 01:50:20+00,240,0.124140,0.131580,7.44
        synth-b,2026-01-06 01:54:50+00,420,0.300000,0.303405,6.81
        synth-b,2026-01-06 02:02:20+00,180,0.303405,0.305250,3.69
        synth-b,2026-01-06 02:05:50+00,300,0.305250,0.308180,5.86
        synth-b,2026-01-06 02:12:20+00,180,0.308180,0.308180,0.0
        synth-a,2026-01-06 02:15:50+00,180,0.131580,0.136710,5.13
        synth-a,2026-01-06 03:18:50+00,300,0.136710,0.144840,8.13
        synth-a,2026-01-06 03:33:50+00,180,0.144840,0.150380,5.54
        synth-a,2026-01-06 04:36:50+00,900,0.150380,0.176100,25.72
        synth-b,2026-01-06 05:51:50+00,720,0.308180,0.310180,4.0
        synth-b,2026-01-06 06:13:50+00,240,0.310180,0.312345,4.33
        synth-b,2026-01-06 06:19:20+00,240,0.312345,0.314720,4.75
        synth-b,2026-01-06 07:23:20+00,600,0.314720,0.321340,13.24
        synth-a,2026-01-06 07:34:50+00,900,0.176100,0.196180,20.08
        synth-a,2026-01-06 07:51:20+00,600,0.196180,0.211670,15.49
        synth-a,2026-01-06 08:01:50+00,240,0.211670,0.218100,6.43
        synth-a,2026-01-06 09:05:50+00,300,0.218100,0.218100,0.0
        synth-b,2026-01-06 10:10:50+00,900,0.321340,0.329040,15.4
        synth-b,2026-01-06 11:25:50+00,420,0.329040,0.333255,8.43
        synth-b,2026-01-06 17:06:10+00,120,0.333255,0.334470,2.43
        synth-b,2026-01-06 22:41:30+00,900,0.334470,0.342310,15.68
        synth-a,2026-01-06 22:58:00+00,240,0.218100,0.224440,6.34
        synth-a,2026-01-06 23:02:30+00,720,0.224440,0.231450,7.01
        synth-a,2026-01-06 23:16:00+00,240,0.231450,0.237880,6.43
        synth-a,2026-01-06 23:30:00+00,240,0.237880,0.243510,5.63
        synth-b,2026-01-06 23:34:30+00,300,0.342310,0.344895,5.17
        synth-b,2026-01-06 23:49:30+00,420,0.344895,0.347755,5.72
        synth-b,2026-01-06 23:57:00+00,600,0.347755,0.353785,12.06
        synth-a,2026-01-07 00:17:00+00,120,0.243510,0.247260,3.75
        synth-a,2026-01-07 00:29:00+00,900,0.247260,0.268860,21.6
        synth-a,2026-01-07 01:44:00+00,900,0.268860,0.291270,22.41
        synth-a,2026-01-07 07:32:20+00,420,0.291270,0.303810,12.54
        synth-a,2026-01-07 07:49:20+00,120,0.303810,0.306740,2.93
        """

    /// How a session's duration is spread over its page turns.
    enum PageTimes: String, CaseIterable, Sendable {
        case even, jitter, outliers
    }

    struct Options: Sendable {
        var charsPerPage = 1_500.0
        var pageTimes = PageTimes.jitter
        /// Log-normal sigma of page times (jitter and outliers).
        var sigma = 0.35
        /// Outliers mode: share of pages that are idle (x6) or skimmed (x0.1).
        var idleShare = 0.04
        var skimShare = 0.04
        var seed: UInt64 = 243
        /// The "next chunk" horizon in pages.
        var chunkPages = 20.0
        /// Rest-of-record predictions count only when at least this long.
        var minRemainingSeconds = 1_800.0
    }

    struct Score: Sendable {
        let name: String
        /// Median absolute % error: this session, next chunk, rest of record.
        var session = Double.nan
        var chunk = Double.nan
        var remaining = Double.nan
        /// Median of log(predicted / actual) over the sessions: the bias.
        var sessionBias = Double.nan
        var predictions = 0
        /// Per 100 page turns: label changes, and rises while reading forward.
        var labelChanges = Double.nan
        var rises = Double.nan
        /// Median |shown change + page time| per turn, seconds.
        var turnJump = Double.nan
        var p90TurnJump = Double.nan
        var turns = 0
    }

    /// Pages per unit of progression for each book, from its sessions.
    static func pagesPerBook(_ sessions: [ReadingSessionRecord]) -> [String: Double] {
        var ratios: [String: [Double]] = [:]
        for s in sessions where s.endProgress - s.startProgress > 1e-4 && s.pages > 0 {
            ratios[s.book, default: []].append(s.pages / (s.endProgress - s.startProgress))
        }
        return ratios.compactMapValues { median($0) }
    }

    static func median(_ values: [Double]) -> Double? {
        let v = values.filter(\.isFinite).sorted()
        guard !v.isEmpty else { return nil }
        return v.count % 2 == 1 ? v[v.count / 2] : (v[v.count / 2 - 1] + v[v.count / 2]) / 2
    }

    static func quantile(_ values: [Double], _ q: Double) -> Double? {
        let v = values.filter(\.isFinite).sorted()
        guard !v.isEmpty else { return nil }
        return v[min(v.count - 1, Int((Double(v.count - 1) * q).rounded()))]
    }

    /// Per-session predictions (nil where the model had no figure) and turn stats.
    struct Trace {
        var sessionPrediction: [Double?] = []
        var chunkPrediction: [Double?] = []
        var remainingPrediction: [Double?] = []
        var labelChanges = 0
        var rises = 0
        var turnJumps: [Double] = []
        var turns = 0
    }

    static func trace<M: ReplayPaceModel>(
        _ model: inout M, sessions: [ReadingSessionRecord], options: Options
    ) -> Trace {
        let pagesPer = pagesPerBook(sessions)
        let bookEnd = Dictionary(sessions.map { ($0.book, $0.endProgress) }, uniquingKeysWith: max)
        var rng = SplitMix64(seed: options.seed)
        var out = Trace()
        for (index, s) in sessions.enumerated() {
            let bookChars = (pagesPer[s.book] ?? 0) * options.charsPerPage
            let speed = model.predictedSpeed(book: s.book)
            func predict(pages: Double) -> Double? {
                speed.map { pages * options.charsPerPage / $0 * 60 }
            }
            out.sessionPrediction.append(s.pages >= 1 ? predict(pages: s.pages) : nil)
            var chunk = 0.0
            for later in sessions[index...] where later.book == s.book {
                chunk += later.pages
                if chunk >= options.chunkPages { break }
            }
            out.chunkPrediction.append(chunk >= options.chunkPages ? predict(pages: chunk) : nil)
            let restPages = ((bookEnd[s.book] ?? s.endProgress) - s.startProgress) * (pagesPer[s.book] ?? 0)
            out.remainingPrediction.append(restPages > 0 ? predict(pages: restPages) : nil)

            model.open(book: s.book, bookChars: bookChars)
            var shown = model.relocate(progress: s.startProgress, at: s.start, isTurn: false)
            let turns = Int(s.pages.rounded())
            if turns > 0, s.endProgress > s.startProgress {
                let times = pageTimes(count: turns, duration: s.duration, options: options, rng: &rng)
                var clock = s.start
                for i in 0..<turns {
                    clock += times[i]
                    let progress = s.startProgress
                        + (s.endProgress - s.startProgress) * Double(i + 1) / Double(turns)
                    let next = model.relocate(progress: progress, at: clock, isTurn: true)
                    if let before = shown, let after = next {
                        out.turns += 1
                        let a = TimeLeftFormatter.displayedMinutes(before)
                        let b = TimeLeftFormatter.displayedMinutes(after)
                        if a != b { out.labelChanges += 1 }
                        if b > a { out.rises += 1 }
                        out.turnJumps.append(abs(after - before + times[i]))
                    }
                    shown = next
                }
            }
            model.close()
        }
        return out
    }

    /// Page times summing to the session's duration, with half a page of
    /// tail (the page left open when the session ended).
    static func pageTimes(
        count: Int, duration: Double, options: Options, rng: inout SplitMix64
    ) -> [Double] {
        var weights: [Double] = (0..<count).map { _ in
            switch options.pageTimes {
            case .even: return 1
            case .jitter: return exp(options.sigma * rng.normal())
            case .outliers:
                var w = exp(options.sigma * rng.normal())
                let u = rng.uniform()
                if u < options.idleShare { w *= 6 } else if u < options.idleShare + options.skimShare { w *= 0.1 }
                return w
            }
        }
        let tail = 0.5 * weights.reduce(0, +) / Double(count)
        let scale = duration / (weights.reduce(0, +) + tail)
        for i in weights.indices { weights[i] *= scale }
        return weights
    }

    /// Scores `model` from a cold start. `only`: the session indexes every
    /// compared model could predict (so cold starts compare like for like).
    static func score<M: ReplayPaceModel>(
        _ model: M, sessions: [ReadingSessionRecord], options: Options, only: Set<Int>? = nil
    ) -> (Score, Trace) {
        var m = model
        let t = trace(&m, sessions: sessions, options: options)
        var score = Score(name: model.name)
        var sessionErr: [Double] = [], chunkErr: [Double] = [], restErr: [Double] = [], bias: [Double] = []
        for (i, s) in sessions.enumerated() where only?.contains(i) ?? true {
            if let p = t.sessionPrediction[i], s.duration > 0 {
                sessionErr.append(abs(p - s.duration) / s.duration)
                bias.append(log(p / s.duration))
            }
            if let p = t.chunkPrediction[i] {
                chunkErr.append(abs(p - actualChunk(i, sessions, options)) / actualChunk(i, sessions, options))
            }
            let rest = sessions[i...].filter { $0.book == s.book }.reduce(0) { $0 + $1.duration }
            if let p = t.remainingPrediction[i], rest >= options.minRemainingSeconds {
                restErr.append(abs(p - rest) / rest)
            }
        }
        score.session = median(sessionErr) ?? .nan
        score.chunk = median(chunkErr) ?? .nan
        score.remaining = median(restErr) ?? .nan
        score.sessionBias = median(bias) ?? .nan
        score.predictions = sessionErr.count
        score.turns = t.turns
        if t.turns > 0 {
            score.labelChanges = Double(t.labelChanges) * 100 / Double(t.turns)
            score.rises = Double(t.rises) * 100 / Double(t.turns)
        }
        score.turnJump = median(t.turnJumps) ?? .nan
        score.p90TurnJump = quantile(t.turnJumps, 0.9) ?? .nan
        return (score, t)
    }

    static func actualChunk(_ index: Int, _ sessions: [ReadingSessionRecord], _ options: Options) -> Double {
        var pages = 0.0, seconds = 0.0
        for later in sessions[index...] where later.book == sessions[index].book {
            pages += later.pages
            seconds += later.duration
            if pages >= options.chunkPages { break }
        }
        return seconds
    }

    /// Scores every model on the sessions all of them could predict.
    static func compare(
        _ models: [any ReplayPaceModel], sessions: [ReadingSessionRecord], options: Options
    ) -> [Score] {
        func predicted(_ model: any ReplayPaceModel) -> Set<Int> {
            var m = model
            let t = trace(&m, sessions: sessions, options: options)
            return Set(t.sessionPrediction.indices.filter {
                t.sessionPrediction[$0] != nil || t.chunkPrediction[$0] != nil
                    || t.remainingPrediction[$0] != nil
            })
        }
        let common = models.map(predicted).reduce(Set(sessions.indices)) { $0.intersection($1) }
        return models.map { score($0, sessions: sessions, options: options, only: common).0 }
    }

    static func table(_ scores: [Score]) -> String {
        func pct(_ v: Double) -> String { v.isNaN ? "-" : String(format: "%.1f%%", v * 100) }
        func num(_ v: Double) -> String { v.isNaN ? "-" : String(format: "%.1f", v) }
        var lines = [
            "| model | session | next 20 pp | rest of record | bias | label changes /100 | rises /100 "
                + "| turn jump s (p50/p90) |",
            "|---|---|---|---|---|---|---|---|",
        ]
        for s in scores {
            lines.append("| \(s.name) | \(pct(s.session)) | \(pct(s.chunk)) | \(pct(s.remaining)) | "
                + "\(String(format: "%+.2f", s.sessionBias)) | \(num(s.labelChanges)) | \(num(s.rises)) | "
                + "\(num(s.turnJump))/\(num(s.p90TurnJump)) |")
        }
        return lines.joined(separator: "\n")
    }
}

/// Deterministic RNG for the replay.
struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func uniform() -> Double { Double(next() >> 11) / Double(1 << 53) }

    mutating func normal() -> Double {
        let u1 = max(uniform(), 1e-12), u2 = uniform()
        return (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
    }
}
