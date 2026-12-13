// Purpose: Task 0180 — the reading-session state machine (shpindex §24.2, §24.4).
// A session opens when a book is on screen in the reader and the app is in the
// foreground. It closes on background, on leaving the reader, or after
// `idleTimeout` with no page turn, scroll or tap (read-aloud playing counts as
// activity). Sessions shorter than `minimumDuration` are dropped; a session is
// split at `maximumDuration` (the server's 86400 s cap).
//
// Key decisions:
// - Pure value type, no clock or timer: every event carries `now`, so the
//   idle/foreground rules are unit-tested without real waits. The recorder
//   (`ReadingSessionRecorder`) feeds it and owns the idle timer.
// - `duration_s` is active time: a session that ends after the idle limit ends
//   at its last activity, not at the close event.
// - Progressions are `totalProgression` in [0, 1]. A session that never saw a
//   position (the book failed to open) is dropped.
// - PDF `pages` are real pages: distinct pages shown during the session, capped
//   at one page per 6 s like the server's estimate. EPUB sends none (§24.2).
//
// @coordinates-with: ReadingSessionRecorder.swift, ReadingStatsStore.swift

import Foundation

struct ReadingSessionRules: Sendable, Equatable {
    var idleTimeout: TimeInterval = 300
    /// Owner-may-flip (task 0180): shorter sessions are not recorded.
    var minimumDuration: TimeInterval = 60
    /// §24.4: the client caps its sessions at 86400 s by starting a new one.
    var maximumDuration: TimeInterval = 86_400
    /// §24.2 / S4: at most one page per 6 s.
    var secondsPerPageCap: TimeInterval = 6
}

/// A book on screen in the reader.
struct ReadingSessionBook: Codable, Sendable, Equatable {
    let fingerprintKey: String
    let hasRealPages: Bool
}

/// The session in progress. Also the force-quit checkpoint.
struct OpenReadingSession: Codable, Sendable, Equatable {
    let id: UUID
    let book: ReadingSessionBook
    let startedAt: Date
    var lastActivity: Date
    var startProgression: Double?
    var endProgression: Double?
    var pagesSeen: Set<Int> = []
}

/// A finished session, ready for the push queue.
struct ClosedReadingSession: Codable, Sendable, Equatable {
    let id: UUID
    let fingerprintKey: String
    let startedAt: Date
    let durationSeconds: Int
    let startProgression: Double
    let endProgression: Double
    let pages: Double?
}

enum ReadingSessionEndReason: String, Sendable {
    case idle, background, leftReader = "left reader", bookChanged = "book changed"
    case maximumLength = "max length", recovered
}

enum ReadingSessionEvent: Sendable, Equatable {
    case started(OpenReadingSession)
    /// `closed` is nil when the session was too short or saw no position.
    case ended(OpenReadingSession, closed: ClosedReadingSession?, reason: ReadingSessionEndReason)
}

struct ReadingSessionMachine: Sendable {
    let rules: ReadingSessionRules
    private let makeID: @Sendable () -> UUID

    private(set) var book: ReadingSessionBook?
    private(set) var isForeground = true
    private(set) var isReadingAloud = false
    private(set) var session: OpenReadingSession?
    private var lastProgression: Double?
    private var lastPage: Int?

    init(rules: ReadingSessionRules = .init(), makeID: @escaping @Sendable () -> UUID = { UUID() }) {
        self.rules = rules
        self.makeID = makeID
    }

    /// When the idle timer should next look: nil with no session or while reading aloud.
    var idleDeadline: Date? {
        guard let session, !isReadingAloud else { return nil }
        return session.lastActivity.addingTimeInterval(rules.idleTimeout)
    }

    // MARK: - Events

    mutating func open(_ opened: ReadingSessionBook, now: Date) -> [ReadingSessionEvent] {
        var events: [ReadingSessionEvent] = []
        if book != nil { events += end(now: now, reason: .bookChanged) }
        book = opened
        lastProgression = nil
        lastPage = nil
        isReadingAloud = false
        if isForeground { events += start(now: now) }
        return events
    }

    /// A page turn or scroll: the new place in the book.
    mutating func position(totalProgression: Double?, page: Int?, now: Date) -> [ReadingSessionEvent] {
        guard book != nil else { return [] }
        if let value = totalProgression, value.isFinite { lastProgression = min(max(value, 0), 1) }
        if let page, page >= 0, book?.hasRealPages == true { lastPage = page }
        let events = touch(now: now)
        if var current = session {
            if current.startProgression == nil { current.startProgression = lastProgression }
            current.endProgression = lastProgression ?? current.endProgression
            if let lastPage, current.book.hasRealPages { current.pagesSeen.insert(lastPage) }
            session = current
        }
        return events
    }

    /// A tap or other touch in the reader.
    mutating func activity(now: Date) -> [ReadingSessionEvent] {
        guard book != nil else { return [] }
        return touch(now: now)
    }

    mutating func readAloud(active: Bool, now: Date) -> [ReadingSessionEvent] {
        guard book != nil, active != isReadingAloud else { return [] }
        let events = touch(now: now)
        isReadingAloud = active
        return events
    }

    mutating func background(now: Date) -> [ReadingSessionEvent] {
        guard isForeground else { return [] }
        let events = end(now: now, reason: .background)
        isForeground = false
        return events
    }

    mutating func foreground(now: Date) -> [ReadingSessionEvent] {
        guard !isForeground else { return [] }
        isForeground = true
        return book == nil ? [] : start(now: now)
    }

    mutating func close(now: Date) -> [ReadingSessionEvent] {
        let events = end(now: now, reason: .leftReader)
        book = nil
        lastProgression = nil
        lastPage = nil
        isReadingAloud = false
        return events
    }

    /// The idle timer fired: closes the session if it has been idle too long.
    /// The book stays on screen; the next activity starts a new session.
    mutating func tick(now: Date) -> [ReadingSessionEvent] {
        guard let session else { return [] }
        if isExpired(session, now: now) { return end(now: now, reason: .idle) }
        if let boundary = capBoundary(session, now: now) {
            // Reading aloud counts as active up to now; otherwise the last real activity.
            let activity = isReadingAloud ? now : session.lastActivity
            return split(at: boundary, now: now, activity: activity)
        }
        return []
    }

    /// Closes a checkpoint left by a force-quit, at its last activity.
    func recover(_ open: OpenReadingSession) -> ClosedReadingSession? {
        finalize(open, end: open.lastActivity)
    }

    // MARK: - Internals

    private func isExpired(_ session: OpenReadingSession, now: Date) -> Bool {
        !isReadingAloud && now.timeIntervalSince(session.lastActivity) > rules.idleTimeout
    }

    private mutating func touch(now: Date) -> [ReadingSessionEvent] {
        guard let current = session else {
            return isForeground && book != nil ? start(now: now) : []
        }
        if isExpired(current, now: now) {
            return end(now: now, reason: .idle) + start(now: now)
        }
        if let boundary = capBoundary(current, now: now) { return split(at: boundary, now: now, activity: now) }
        session?.lastActivity = max(current.lastActivity, now)
        return []
    }

    /// §24.4: the client caps a session at 86400 s by closing it and starting a
    /// new one. The cut is exactly at the cap, so no reading time is clipped.
    private func capBoundary(_ session: OpenReadingSession, now: Date) -> Date? {
        let boundary = session.startedAt.addingTimeInterval(rules.maximumDuration)
        return now >= boundary ? boundary : nil
    }

    /// `activity`: the last real activity, which the new session carries if it
    /// is after the cut.
    private mutating func split(at boundary: Date, now: Date, activity: Date) -> [ReadingSessionEvent] {
        var events = end(now: boundary, reason: .maximumLength) + start(now: boundary)
        if session != nil {
            session?.lastActivity = max(boundary, activity)
            // Still past the cap (a long stretch of narration): cut again.
            if let current = session, let next = capBoundary(current, now: now) {
                events += split(at: next, now: now, activity: activity)
            }
        }
        return events
    }

    private mutating func start(now: Date) -> [ReadingSessionEvent] {
        guard let book, isForeground, session == nil else { return [] }
        var opened = OpenReadingSession(
            id: makeID(), book: book, startedAt: now, lastActivity: now,
            startProgression: lastProgression, endProgression: lastProgression
        )
        if let lastPage, book.hasRealPages { opened.pagesSeen.insert(lastPage) }
        session = opened
        return [.started(opened)]
    }

    private mutating func end(now: Date, reason: ReadingSessionEndReason) -> [ReadingSessionEvent] {
        guard let current = session else { return [] }
        session = nil
        let endTime: Date
        if isReadingAloud {
            endTime = now
        } else {
            // Past the idle limit the reader was away: count up to the last activity.
            endTime = now.timeIntervalSince(current.lastActivity) > rules.idleTimeout ? current.lastActivity : now
        }
        return [.ended(current, closed: finalize(current, end: endTime), reason: reason)]
    }

    private func finalize(_ open: OpenReadingSession, end: Date) -> ClosedReadingSession? {
        let raw = min(end.timeIntervalSince(open.startedAt), rules.maximumDuration)
        guard raw >= rules.minimumDuration, raw >= 1,
              let startProgression = open.startProgression ?? open.endProgression,
              let endProgression = open.endProgression ?? open.startProgression else { return nil }
        let duration = Int(raw.rounded(.down))
        var pages: Double?
        if open.book.hasRealPages, !open.pagesSeen.isEmpty {
            let cap = (Double(duration) / rules.secondsPerPageCap).rounded(.down)
            pages = min(Double(open.pagesSeen.count), max(cap, 0), 10_000)
        }
        return ClosedReadingSession(
            id: open.id, fingerprintKey: open.book.fingerprintKey, startedAt: open.startedAt,
            durationSeconds: duration, startProgression: startProgression,
            endProgression: endProgression, pages: pages
        )
    }
}
