// Purpose: Main-actor face of the in-app update center (task 0219). Holds the list and
// unread count the library bell and the inbox sheet show, and turns sync failure and
// recovery into the "N changes waiting" entry.
//
// Key decisions:
// - `pendingChangeCount` is a seam. Today it is the pending position-op count; task 0218's
//   coordinator count is passed in by the coordinator; the seam remains for tests.
// - Reloads are triggered by `.updateCenterDidChange`, which the store posts from its
//   actor, so the observer hops to main with `addMainActorObserver`.
// - A late reload never reverses a user action: every reload reads the store afresh, and
//   user actions write to the store first.
//
// @coordinates-with: PersistenceActor+UpdateCenter.swift, ShpindexSyncCoordinator.swift

import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class UpdateCenter {
    private(set) var entries: [UpdateEntryRecord] = []
    private(set) var unreadCount = 0

    @ObservationIgnored private let store: PersistenceActor
    @ObservationIgnored private let pendingChangeCount: @Sendable () async -> Int
    @ObservationIgnored private var observer: (any NSObjectProtocol)?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    /// Bumped by sign-out so a reload that started earlier cannot publish old rows.
    @ObservationIgnored private var generation = 0

    init(store: PersistenceActor, pendingChangeCount: (@Sendable () async -> Int)? = nil) {
        self.store = store
        self.pendingChangeCount = pendingChangeCount ?? { [store] in
            (try? await store.pendingPositionOpCount()) ?? 0
        }
        observer = NotificationCenter.default.addMainActorObserver(
            forName: .updateCenterDidChange
        ) { [weak self] in self?.refresh() }
        refresh()
    }

    isolated deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    /// Reloads the list and count from the store.
    func refresh() {
        reloadTask?.cancel()
        let started = generation
        reloadTask = Task { [store] in
            let rows = await store.fetchUpdateEntries()
            let unread = await store.unreadUpdateCount()
            guard !Task.isCancelled, started == generation else { return }
            entries = rows
            unreadCount = unread
        }
    }

    func markAllRead() {
        // Optimistic, then durable; the store notification reloads the truth.
        entries = entries.map { UpdateEntryRecord(
            id: $0.id, kind: $0.kind, fingerprintKey: $0.fingerprintKey, title: $0.title,
            detail: $0.detail, createdAt: $0.createdAt, isRead: true,
            bookServerId: $0.bookServerId, team: $0.team
        ) }
        unreadCount = 0
        Task { [store] in await store.markAllUpdatesRead() }
    }

    /// The saved reading position on this device (task 0236: splits a teammate row's notes).
    func savedPosition(fingerprintKey: String) async -> Locator? {
        try? await store.loadPosition(bookFingerprintKey: fingerprintKey)
    }

    func markRead(_ id: UUID) {
        Task { [store] in await store.markUpdateRead(id: id) }
    }

    // MARK: - Sync hooks

    /// Failure and recovery writes run in order, so a slow failure write can never land
    /// after the success that cleared it.
    /// `pending` is the coordinator's own count (task 0218) when it has one; otherwise the seam is asked.
    func syncFailed(pending knownPending: Int? = nil) {
        let previous = syncTask
        let started = generation
        syncTask = Task { [weak self, store, pendingChangeCount] in
            await previous?.value
            // A failure that outlived its account must not write into the next one's inbox.
            guard let self, generation == started else { return }
            let pending = if let knownPending { knownPending } else { await pendingChangeCount() }
            guard generation == started else { return }
            await store.recordSyncProblem(pendingCount: pending)
        }
    }

    func syncSucceeded() {
        let previous = syncTask
        syncTask = Task { [store] in
            await previous?.value
            await store.clearSyncProblems()
        }
    }

    func accountDidSignOut() {
        generation += 1
        reloadTask?.cancel()
        let previous = syncTask
        syncTask = Task { [store] in
            await previous?.value
            await store.deleteAllUpdateEntries()
        }
        entries = []
        unreadCount = 0
    }

    /// The signed-in account changed or ended. Call it once the sync cycle has drained,
    /// so nothing of the old account can land afterwards: returns after the wipe committed.
    func accountDidChange() async {
        accountDidSignOut()
        await syncTask?.value
    }
}

extension EnvironmentValues {
    @Entry var updateCenter: UpdateCenter?
}
