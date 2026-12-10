// Purpose: Task 0108 — the reader-side holder for the speed estimator. It is a
// plain (non-observable) object so feeding it never invalidates a view; the
// host reads back a label only when a page change produces a new one.
// Everything is a no-op while the "Show time left" setting is off.
//
// @coordinates-with: ReadingSpeedEstimator.swift, ReadingSpeedStore.swift,
//   ReadiumEPUBHost+BottomChrome.swift, ReadiumEPUBHost+Navigation.swift

import Foundation

struct TimeLeftReadout: Equatable, Sendable {
    let compact: String
    let spoken: String
}

@MainActor
final class ReadingSpeedTracker {
    /// Characters per Readium position (the engine's ~1024-char chunks).
    static let charsPerPosition = 1_024.0
    /// How long after a successful turn a relocation still counts as its landing.
    static let turnLandingWindow: TimeInterval = 1.5

    private(set) var isEnabled = false
    private var estimator = ReadingSpeedEstimator(seed: nil)
    private var store = ReadingSpeedStore()
    private var bookKey: String?
    private var bookChars = 0.0
    /// When the last successful page turn returned. Readium reports the new
    /// location asynchronously (~0.3 s later), after the turn call has
    /// returned, so the mark must outlive the call for a short window.
    private var pendingTurnAt: Date?
    private var turnInFlight = false
    private var seeded = false

    func configure(bookKey: String, store: ReadingSpeedStore = ReadingSpeedStore()) {
        guard self.bookKey != bookKey else { return }
        self.bookKey = bookKey
        self.store = store
        seeded = false
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if !enabled { clearTurn(); estimator.interrupt() }
    }

    func setBookPositions(_ count: Int) {
        bookChars = count > 0 ? Double(count) * Self.charsPerPosition : 0
    }

    /// A page turn is about to ask the navigator to move; the next relocation
    /// is its landing. Jumps never call this.
    func turnStarted() { if isEnabled { turnInFlight = true; pendingTurnAt = nil } }

    /// The navigator call returned. A successful turn stays pending until its
    /// (asynchronous) relocation arrives or the landing window passes.
    func turnEnded(turned: Bool, now: Date = Date()) {
        turnInFlight = false
        pendingTurnAt = (isEnabled && turned) ? now : nil
    }

    func interrupt() { if isEnabled { estimator.interrupt(); clearTurn() } }

    private func clearTurn() { turnInFlight = false; pendingTurnAt = nil }

    /// Feeds the page now shown and returns the readout to display, or nil
    /// (disabled, cold start, no book length yet).
    func relocated(progress: Double, now: Date = Date()) -> TimeLeftReadout? {
        guard isEnabled, let bookKey else { return nil }
        seedIfNeeded(bookKey)
        var isTurn = turnInFlight
        if let at = pendingTurnAt, now.timeIntervalSince(at) <= Self.turnLandingWindow { isTurn = true }
        clearTurn()
        let sampled = estimator.observe(
            progress: progress, at: now, bookChars: bookChars, isPageTurn: isTurn)
        if sampled, let stored = estimator.stored { store.save(stored, forBook: bookKey) }
        return readout(progress: progress)
    }

    private func seedIfNeeded(_ bookKey: String) {
        guard !seeded else { return }
        estimator = ReadingSpeedEstimator(seed: store.seed(forBook: bookKey))
        seeded = true
    }

    /// Re-evaluates for the current progress (setting just turned on, or the
    /// book length just arrived) without recording a page.
    func readout(progress: Double) -> TimeLeftReadout? {
        guard isEnabled, let bookKey else { return nil }
        seedIfNeeded(bookKey)
        guard let seconds = estimator.timeLeft(progress: progress, bookChars: bookChars)
        else { return nil }
        return TimeLeftReadout(
            compact: TimeLeftFormatter.compact(seconds: seconds),
            spoken: TimeLeftFormatter.spoken(seconds: seconds))
    }
}
