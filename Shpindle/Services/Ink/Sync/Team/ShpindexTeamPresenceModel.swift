// Purpose: Teammate presence polling (task 0016 + Eli's real-time amendment).
// While the reader is foregrounded the model polls teammate positions every
// ~12 s, slows to ~60 s after a quiet spell, and stops in the background. A
// solo user (no teammates) never polls positions; membership is rechecked rarely.
// Failures keep the last known snapshot (no error UI).
//
// @coordinates-with: ShpindexTeamPresence.swift, TeamPresenceHost.swift

import Foundation
import Observation

@MainActor
@Observable
final class ShpindexTeamPresenceModel {
    /// Fetches members and, when there are teammates, their positions for the book.
    /// `members` is the cheap membership check; `positions` the per-book poll.
    struct Source: Sendable {
        var members: @Sendable () async throws -> [TeamMember]
        /// Task 0227: the same call, also giving the signed-in user's own row. Used
        /// instead of `members` when set.
        var membersWithCurrent: (@Sendable () async throws -> (teammates: [TeamMember], current: TeamMember?))? = nil
        var positions: @Sendable () async throws -> [TeammatePosition]
        /// Task 0099: teammates' annotations for the book. Nil when not wanted.
        var annotations: (@Sendable () async throws -> [TeammateAnnotation])?
        /// Last known members and annotations, shown until the first poll lands.
        var loadCache: (@Sendable () -> TeamAnnotationCache.Entry?)?
        var saveCache: (@Sendable (TeamAnnotationCache.Entry) -> Void)?
        /// Drops the cached copy once the user is confirmed to have no teammates.
        var clearCache: (@Sendable () -> Void)?
    }

    typealias Delay = @Sendable (Duration) async throws -> Void

    static let activeInterval: Duration = .seconds(12)
    static let idleInterval: Duration = .seconds(60)
    static let soloRecheckInterval: Duration = .seconds(300)
    /// Without local page changes for this long the poll slows to `idleInterval`.
    static let idleAfter: Duration = .seconds(90)

    /// What the reader draws. Already empty for a solo user.
    private(set) var snapshot = TeamPresenceSnapshot.empty
    private(set) var pollCount = 0
    /// Task 0227: the signed-in user as teammates see them (badge letter, colour).
    private(set) var currentMember: TeamMember?

    @ObservationIgnored private let source: Source
    @ObservationIgnored private let delay: Delay
    @ObservationIgnored private let clock = ContinuousClock()
    @ObservationIgnored private var lastActivity: ContinuousClock.Instant
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var members: [TeamMember] = []
    /// True only after a successful /v1/team call that returned no teammates.
    @ObservationIgnored private var confirmedSolo = false

    init(source: Source, delay: @escaping Delay = { try await Task.sleep(for: $0) }) {
        self.source = source
        self.delay = delay
        lastActivity = clock.now
        if let cached = source.loadCache?(), !cached.members.isEmpty {
            snapshot = TeamPresenceSnapshot(members: cached.members, positions: [], annotations: cached.annotations)
            currentMember = cached.current
        }
    }

    var isPolling: Bool { task != nil }

    /// The reader moved (page turn); keeps the fast cadence.
    func noteActivity() { lastActivity = clock.now }

    /// Foreground and book open: poll. Safe to call repeatedly.
    func start() {
        guard task == nil else { return }
        noteActivity()
        task = Task { [weak self] in await self?.run() }
    }

    /// Background, book closed, or presence turned off.
    func stop() {
        task?.cancel()
        task = nil
    }

    private func run() async {
        while !Task.isCancelled {
            await pollOnce()
            guard !Task.isCancelled else { return }
            do { try await delay(nextInterval()) } catch { return }
        }
    }

    func nextInterval() -> Duration {
        if confirmedSolo { return Self.soloRecheckInterval }
        return clock.now - lastActivity > Self.idleAfter ? Self.idleInterval : Self.activeInterval
    }

    /// One cycle: refresh membership when unknown, then positions. Errors keep the cache.
    func pollOnce() async {
        pollCount += 1
        do {
            if members.isEmpty {
                if let fetch = source.membersWithCurrent {
                    let result = try await fetch()
                    members = result.teammates
                    if let current = result.current { currentMember = current }
                } else {
                    members = try await source.members()
                }
                confirmedSolo = members.isEmpty
            }
            guard !members.isEmpty else {
                snapshot = .empty
                source.clearCache?()
                return
            }
            let positions = try await source.positions()
            guard !Task.isCancelled else { return }
            // A failed annotations fetch keeps the last known copy (no error UI).
            var annotations = snapshot.annotations
            if let fetch = source.annotations, let fresh = try? await fetch() {
                // Encoding and writing up to 4 MB is main-actor work: only when it changed.
                if fresh != snapshot.annotations || members != snapshot.members {
                    source.saveCache?(.init(members: members, annotations: fresh, current: currentMember))
                }
                annotations = fresh
            }
            guard !Task.isCancelled else { return }
            snapshot = TeamPresenceSnapshot(members: members, positions: positions, annotations: annotations)
            // A teammate we have not heard of joined: reload membership next cycle.
            if positions.contains(where: { position in !members.contains { $0.id == position.userId } }) {
                members = []
            }
        } catch {
            // Offline or server trouble: keep what we last knew, show nothing new.
        }
    }
}
