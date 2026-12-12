// Purpose: Task 0108 — the reader-side holder for the speed estimator. It is a
// plain (non-observable) object so feeding it never invalidates a view; the
// host reads back a label only when a page change produces a new one.
// Everything is a no-op while the "Show time left" setting is off.
//
// Task 0120: shows "Estimating pace…" until there is a figure; the figure
// appears after two page turns and then refreshes every second accepted
// sample (a jump still updates it at once, because progress changed). The
// gate no longer depends on the stored EPUB layout. DEBUG builds log every
// turn mark and sample under the `TimeLeft` category.
//
// @coordinates-with: ReadingSpeedEstimator.swift, ReadingSpeedStore.swift,
//   ReadiumEPUBHost+BottomChrome.swift, ReadiumEPUBHost+Navigation.swift,
//   ReadiumEPUBHost+PageMap.swift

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
    /// Task 0120: accepted samples between refreshes of the shown figure.
    static let refreshEverySamples = 2

    private(set) var isEnabled = false
    private var estimator = ReadingSpeedEstimator(seed: nil)
    private var store = ReadingSpeedStore()
    /// Task 0114: this book session's blend base for the global default,
    /// taken at the first save so the session blends into it once.
    private var session: ReadingSpeedStore.Session?
    private var bookKey: String?
    private var bookChars = 0.0
    /// When the last successful page turn returned. Readium reports the new
    /// location asynchronously (~0.3 s later), after the turn call has
    /// returned, so the mark must outlive the call for a short window.
    private var pendingTurnAt: Date?
    private var turnInFlight = false
    private var seeded = false
    /// The speed behind the shown figure; it moves every `refreshEverySamples`.
    private var shownSpeed: Double?
    private var samplesSinceRefresh = 0
    private var shown: TimeLeftReadout?
    /// The progress of the last relocation, to tell a re-report from a move.
    private var lastProgress: Double?

    func configure(bookKey: String, store: ReadingSpeedStore = ReadingSpeedStore()) {
        guard self.bookKey != bookKey else { return }
        self.bookKey = bookKey
        self.store = store
        session = nil
        seeded = false
        shown = nil
        lastProgress = nil
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        Self.log("enabled=\(enabled)")
        if !enabled { clearTurn(); estimator.interrupt(); shown = nil; lastProgress = nil }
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
        var refreshed = false
        if outcome == .sampled {
            if let stored = estimator.stored {
                let session = session ?? store.beginSession()
                self.session = session
                store.save(stored, forBook: bookKey, session: session)
            }
            samplesSinceRefresh += 1
            if shownSpeed == nil || samplesSinceRefresh >= Self.refreshEverySamples,
               let speed = estimator.trustedSpeed {
                shownSpeed = speed
                samplesSinceRefresh = 0
                refreshed = true
            }
        }
        Self.log("""
            sample \(outcome == .sampled ? "accepted" : "rejected") reason=\(outcome.rawValue) \
            turn=\(isTurn) landing=\(landing) progress=\(String(format: "%.5f", progress)) \
            samples=\(estimator.samples) refreshed=\(refreshed)
            """)
        // A page turn keeps the figure until it is due a refresh, so it does
        // not jitter, and so does a re-report of the same page (no turn mark).
        // Anything else (a jump, the opening page) moved progress.
        if !refreshed, isTurn || samePlace, let shown, !shown.isEstimating { return shown }
        return readout(progress: progress)
    }

    /// Less than one character apart (or exactly equal while the length is unknown).
    private func isSamePlace(_ a: Double, _ b: Double) -> Bool {
        let delta = abs(a - b)
        return bookChars > 0 ? delta * bookChars < 1 : delta < 1e-9
    }

    private func seedIfNeeded(_ bookKey: String) {
        guard !seeded else { return }
        estimator = ReadingSpeedEstimator(seed: store.seed(forBook: bookKey))
        shownSpeed = estimator.trustedSpeed
        samplesSinceRefresh = 0
        seeded = true
    }

    /// Re-evaluates for the current progress (setting just turned on, the
    /// book length just arrived, or a jump) without recording a page.
    func readout(progress: Double) -> TimeLeftReadout? {
        guard isEnabled, let bookKey else { return nil }
        seedIfNeeded(bookKey)
        let value = shownSpeed
            .flatMap { ReadingSpeedEstimator.timeLeft(progress: progress, bookChars: bookChars, speed: $0) }
            .map { TimeLeftReadout(
                compact: TimeLeftFormatter.compact(seconds: $0),
                spoken: TimeLeftFormatter.spoken(seconds: $0)) }
            ?? .estimating
        shown = value
        return value
    }

    static func log(_ message: @autoclosure () -> String) {
        #if DEBUG
        let text = message()
        Logger(subsystem: "com.elialbert.shpindle", category: "TimeLeft")
            .notice("\(text, privacy: .public)")
        #endif
    }
}
