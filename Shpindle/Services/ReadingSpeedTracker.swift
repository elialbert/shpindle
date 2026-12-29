// Purpose: Task 0108 — the reader-side holder for the speed estimator. It is a
// plain (non-observable) object so feeding it never invalidates a view; the
// host reads back a label only when a page change produces a new one.
// Everything is a no-op while the "Show time left" setting is off.
//
// Task 0120: shows "Estimating pace…" until there is a figure; the figure
// appears after two page turns. The gate no longer depends on the stored EPUB
// layout. DEBUG builds log every turn mark and sample under `TimeLeft`.
//
// Task 0243: the estimator keeps a book pace and a global pace (shrinkage,
// robust updates, adaptive idle cut). The figure is recomputed on every
// relocation and goes through `TimeLeftDisplay`, which counts down at once
// but holds small rises while reading forward (0120 held the speed for two
// samples instead). The `TimeLeft` log line carries the estimator's inputs
// and outputs.
//
// @coordinates-with: ReadingSpeedEstimator.swift, ReadingSpeedStore.swift,
//   ReadiumEPUBHost+BottomChrome.swift, ReadiumEPUBHost+Navigation.swift,
//   ReadiumEPUBHost+PageMap.swift, ShpindleTests/Services/ReadingTimeReplay.swift

import Foundation
import OSLog

struct TimeLeftReadout: Equatable, Sendable {
    let compact: String
    let spoken: String
    var isEstimating = false

    /// Task 0120: shown while the setting is on and there is no figure yet.
    static let estimating = TimeLeftReadout(
        compact: "Estimating pace…", spoken: "Estimating reading pace", isEstimating: true)
}

/// Task 0120: whether the time-left readout runs in a reader. It used to
/// require the stored layout to be `.paged`, but EPUB renders paged whatever
/// that (shared, synced) preference says, and the settings panel offers the
/// toggle on that basis. A phone that never stored "paged" computed nothing.
enum TimeLeftGate {
    static func isActive(showTimeLeft: Bool, layout: EPUBLayoutPreference, format: BookFormat?) -> Bool {
        showTimeLeft && (format == .epub || layout == .paged)
    }
}

@MainActor
final class ReadingSpeedTracker {
    /// Characters per Readium position (the engine's ~1024-char chunks).
    static let charsPerPosition = 1_024.0
    /// How long after a successful turn a relocation still counts as its landing.
    static let turnLandingWindow: TimeInterval = 1.5

    private(set) var isEnabled = false
    private var estimator = ReadingSpeedEstimator(global: nil, book: nil)
    private var store = ReadingSpeedStore()
    private var bookKey: String?
    private var bookChars = 0.0
    /// When the last successful page turn returned. Readium reports the new
    /// location asynchronously (~0.3 s later), after the turn call has
    /// returned, so the mark must outlive the call for a short window.
    private var pendingTurnAt: Date?
    private var turnInFlight = false
    private var seeded = false
    /// Task 0243: what the reader is shown (counts down, holds small rises).
    private var display = TimeLeftDisplay()
    /// The progress of the last relocation, to tell a re-report from a move.
    private var lastProgress: Double?

    func configure(bookKey: String, store: ReadingSpeedStore = ReadingSpeedStore()) {
        guard self.bookKey != bookKey else { return }
        self.bookKey = bookKey
        self.store = store
        seeded = false
        display.reset()
        lastProgress = nil
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        Self.log("enabled=\(enabled)")
        if !enabled { clearTurn(); estimator.interrupt(); display.reset(); lastProgress = nil }
    }

    func setBookPositions(_ count: Int) {
        bookChars = count > 0 ? Double(count) * Self.charsPerPosition : 0
        Self.log("book positions=\(count)")
    }

    /// A page turn is about to ask the navigator to move; the next relocation
    /// is its landing. Jumps never call this.
    func turnStarted() {
        guard isEnabled else { return }
        turnInFlight = true
        pendingTurnAt = nil
        Self.log("turn started")
    }

    /// The navigator call returned. A successful turn stays pending until its
    /// (asynchronous) relocation arrives or the landing window passes.
    func turnEnded(turned: Bool, now: Date = Date()) {
        turnInFlight = false
        pendingTurnAt = (isEnabled && turned) ? now : nil
        if isEnabled { Self.log("turn ended turned=\(turned)") }
    }

    func interrupt() {
        guard isEnabled else { return }
        estimator.interrupt()
        clearTurn()
        Self.log("interrupted (left the page)")
    }

    private func clearTurn() { turnInFlight = false; pendingTurnAt = nil }

    /// Feeds the page now shown and returns the readout to display: nil when
    /// disabled, `.estimating` until there is a figure.
    func relocated(progress: Double, now: Date = Date()) -> TimeLeftReadout? {
        guard isEnabled, let bookKey else { return nil }
        seedIfNeeded(bookKey)
        var isTurn = turnInFlight
        var landing = turnInFlight ? "in flight" : "none"
        if let at = pendingTurnAt {
            let delay = now.timeIntervalSince(at)
            landing = String(format: "%.2fs after turn", delay)
            if delay <= Self.turnLandingWindow { isTurn = true }
        }
        clearTurn()
        let samePlace = lastProgress.map { isSamePlace($0, progress) } ?? false
        lastProgress = progress
        let outcome = estimator.observe(
            progress: progress, at: now, bookChars: bookChars, isPageTurn: isTurn)
        if outcome == .sampled {
            store.save(global: estimator.global, book: estimator.book, forBook: bookKey)
        }
        // A page turn or a re-report of the same page holds a small rise;
        // anything else (a jump, the opening page) shows the new figure.
        let value = readout(progress: progress, holdRises: isTurn || samePlace)
        Self.log(Self.describe(
            outcome: outcome, isTurn: isTurn, landing: landing, progress: progress,
            estimator: estimator, shown: display.seconds))
        return value
    }

    /// One `TimeLeft` line with the estimator's inputs and outputs (0243).
    private static func describe(
        outcome: ReadingSpeedEstimator.Outcome, isTurn: Bool, landing: String, progress: Double,
        estimator: ReadingSpeedEstimator, shown: TimeInterval?
    ) -> String {
        func pace(_ p: StoredReadingSpeed?) -> String {
            p.map { String(format: "%.0f/%d/%.2f", $0.charsPerMinute, $0.samples, $0.spread ?? -1) } ?? "-"
        }
        var page = "-"
        if isTurn, let s = estimator.lastSample {
            page = String(format: "%.1fs/%.0fch/%.0fcpm/cut%.0fs", s.seconds, s.chars, s.charsPerMinute, s.idleCut)
        }
        let speed = estimator.trustedSpeed.map { String(format: "%.0f", $0) } ?? "-"
        let left = shown.map { String(format: "%.0f", $0) } ?? "-"
        return """
            sample \(outcome == .sampled ? "accepted" : "rejected") reason=\(outcome.rawValue) \
            turn=\(isTurn) landing=\(landing) progress=\(String(format: "%.5f", progress)) \
            page=\(page) book=\(pace(estimator.book)) global=\(pace(estimator.global)) \
            speed=\(speed) shownSeconds=\(left) samples=\(estimator.samples)
            """
    }

    /// Less than one character apart (or exactly equal while the length is unknown).
    private func isSamePlace(_ a: Double, _ b: Double) -> Bool {
        let delta = abs(a - b)
        return bookChars > 0 ? delta * bookChars < 1 : delta < 1e-9
    }

    private func seedIfNeeded(_ bookKey: String) {
        guard !seeded else { return }
        estimator = ReadingSpeedEstimator(global: store.global(), book: store.book(bookKey))
        display.reset()
        seeded = true
    }

    /// Re-evaluates for the current progress (setting just turned on, the
    /// book length just arrived, or a jump) without recording a page.
    func readout(progress: Double) -> TimeLeftReadout? {
        guard isEnabled, let bookKey else { return nil }
        seedIfNeeded(bookKey)
        return readout(progress: progress, holdRises: false)
    }

    private func readout(progress: Double, holdRises: Bool) -> TimeLeftReadout {
        guard let left = estimator.timeLeft(progress: progress, bookChars: bookChars) else {
            display.reset()
            return .estimating
        }
        let seconds = display.update(left, holdRises: holdRises)
        return TimeLeftReadout(
            compact: TimeLeftFormatter.compact(seconds: seconds),
            spoken: TimeLeftFormatter.spoken(seconds: seconds))
    }

    static func log(_ message: @autoclosure () -> String) {
        #if DEBUG
        let text = message()
        TailLogger(subsystem: "com.elialbert.shpindle", category: "TimeLeft")
            .notice("\(text, privacy: .public)")
        #endif
    }
}
