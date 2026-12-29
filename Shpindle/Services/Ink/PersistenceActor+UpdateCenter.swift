// Purpose: Store side of the in-app update center (task 0219): records entries the pull
// paths notice, dedupes and prunes them, and serves the list to the UI.
//
// Key decisions:
// - Recording never throws into sync: every write path uses `try?`, and a container
//   without `UpdateEntry` just records nothing.
// - Dedupe: one UNREAD entry per (kind, book). A repeat refreshes it, so a page turn
//   storm collapses into one row. A sync problem is a single row whose `createdAt`
//   stays at the first failure ("unreachable since 14:02").
// - Prune on every record: drop entries older than 30 days, keep the newest 200.
// - A category switched off in Settings records nothing.
//
// @coordinates-with: UpdateEntry.swift, PersistenceActor+InkReconcile.swift, UpdateCenter.swift

import Foundation
import UIKit
import SwiftData
import os

extension PersistenceActor {
    /// Task 0238: why a teammate note did or did not become an update row (uploaded with
    /// diagnostics). Counts and server ids only, never note text.
    private static let teamNotesLogger = TailLogger(subsystem: "com.elialbert.shpindle", category: "UpdateCenter")

    static let updateEntryCap = 200
    static let updateEntryMaxAge: TimeInterval = 30 * 24 * 60 * 60

    // MARK: - Draft builders (called inside the pull context)

    /// Live books the server lists that this device has neither synced before nor holds locally.
    /// Must run BEFORE `upsertSyncedBooks`.
    func newSharedBookDrafts(
        _ records: [ShpindexBookRecord], ownUserId: String? = nil, in context: ModelContext
    ) -> [UpdateDraft] {
        guard UpdateCategory.sharedBooks.isEnabled(), !records.isEmpty else { return [] }
        let known = Set(((try? context.fetch(FetchDescriptor<ShpindexSyncedBook>())) ?? []).map(\.bookId))
        var seen = Set<String>()
        var drafts: [UpdateDraft] = []
        for record in records where !record.removed && !record.purged && !known.contains(record.bookId) {
            guard seen.insert(record.bookId).inserted else { continue }
            // A book this user added themselves is not news (task 0222).
            if let ownUserId, let adder = record.addedBy, adder.userId.lowercased() == ownUserId.lowercased() { continue }
            if let key = record.fingerprintKey, localBookTitle(fingerprintKey: key, in: context) != nil { continue }
            drafts.append(UpdateDraft(
                kind: .sharedBook, bookServerId: record.bookId, fingerprintKey: record.fingerprintKey,
                title: record.title, detail: Self.sharedBookDetail(adder: record.addedBy?.username, title: record.title)
            ))
        }
        return drafts
    }

    /// "<Name> added “<Title>”", or today's wording when the feed names nobody.
    static func sharedBookDetail(adder: String?, title: String?) -> String {
        guard let adder else { return "New book in the shared library" }
        guard let title else { return "\(adder) added a book" }
        return "\(adder) added \u{201C}\(title)\u{201D}"
    }

    /// The name this device registered with at login (`ShpindexAccount.login`), which the
    /// server echoes back as `device_name` on rows this device pushed.
    static var thisDeviceName: String {
        let name = String(UIDevice.current.name.unicodeScalars.prefix(255))
        return name.isEmpty ? "iOS device" : name
    }

    /// Position moves from this device are its own pushes coming back, not news. The
    /// server's `device_id` decides when both ids are known; names are only the fallback
    /// (two phones can share a name).
    func movedDrafts(
        positions: [(bookId: String, deviceName: String?, deviceId: String?)], highlightBookIds: Set<String>,
        ownDeviceName: String = PersistenceActor.thisDeviceName, ownDeviceId: String? = nil
    ) -> [UpdateDraft] {
        func isOwn(_ moved: (bookId: String, deviceName: String?, deviceId: String?)) -> Bool {
            if let ownDeviceId, let id = moved.deviceId { return id.lowercased() == ownDeviceId.lowercased() }
            return moved.deviceName == ownDeviceName
        }
        var drafts: [UpdateDraft] = []
        if UpdateCategory.myDevices.isEnabled() {
            var seen = Set<String>()
            for moved in positions where !isOwn(moved) && seen.insert(moved.bookId).inserted {
                let device = moved.deviceName.flatMap { $0.isEmpty ? nil : String($0.prefix(60)) }
                drafts.append(UpdateDraft(
                    kind: .positionMoved, bookServerId: moved.bookId,
                    detail: "Position updated from \(device ?? "another device")"
                ))
            }
            for bookId in highlightBookIds.sorted() {
                drafts.append(UpdateDraft(
                    kind: .highlightsMoved, bookServerId: bookId, detail: "Highlights updated from another device"
                ))
            }
        }
        return drafts
    }

    /// One draft per teammate writing session on a book that got new highlights or notes
    /// (tasks 0236, 0245). A session is one person's notes in one book, each within 45 min of
    /// the one before, by the note's own created time. `recordUpdates` joins a draft to the
    /// row of the session it continues, so a later pull never splits one sitting in two.
    /// Books this device lacks are dropped later by `recordUpdates`.
    func teamNoteDrafts(_ signals: [TeamNoteSignal], names: [String: String], now: Date = Date()) -> [UpdateDraft] {
        guard UpdateCategory.teammates.isEnabled(), !signals.isEmpty else { return [] }
        var order: [String] = []
        var byBook: [String: [TeamNoteSignal]] = [:]
        for signal in signals {
            if byBook[signal.bookId] == nil { order.append(signal.bookId) }
            byBook[signal.bookId, default: []].append(signal)
        }
        let parsed = rememberTeamNotes(byBook, names: names)
        var drafts: [UpdateDraft] = []
        for bookId in order {
            // Only ids never announced: an edit of a just-announced note is not news.
            let all = byBook[bookId] ?? []
            let fresh = TeamUpdateNoteStore.standard.claimUnannounced(all.compactMap(\.annotationId), bookId: bookId)
            let news = all.filter { $0.annotationId.map(fresh.contains) ?? true }
            Self.teamNotesLogger.notice(
                "Team notes: book \(bookId, privacy: .public), new \(all.count, privacy: .public), already announced \(all.count - news.count, privacy: .public)"
            )
            guard !news.isEmpty else { continue }
            func created(_ signal: TeamNoteSignal) -> Date {
                signal.annotationId.flatMap { parsed[bookId]?[$0] } ?? now
            }
            var byUser: [String: [TeamNoteSignal]] = [:]
            var users: [String] = []
            for signal in news {
                if byUser[signal.userId] == nil { users.append(signal.userId) }
                byUser[signal.userId, default: []].append(signal)
            }
            for user in users {
                for run in TeamNoteSessions.split(byUser[user] ?? [], date: created) {
                    let times = run.map(created)
                    drafts.append(UpdateDraft(
                        kind: .teamAnnotations, bookServerId: bookId,
                        detail: Self.teamNoteDetail(run, names: names),
                        noteIds: run.compactMap(\.annotationId),
                        session: TeamSessionSpan(
                            userId: user, first: times.min() ?? now, last: times.max() ?? now)
                    ))
                }
            }
        }
        return drafts
    }

    /// Keeps the notes behind each row (what the expanded row lists) in the side store,
    /// parsed the way the reader parses them. The store holds only what the list needs.
    /// Returns each parsed note's created time by book and annotation id.
    private func rememberTeamNotes(_ byBook: [String: [TeamNoteSignal]], names: [String: String]) -> [String: [String: Date]] {
        let context = ModelContext(modelContainer)
        let synced = (try? context.fetch(FetchDescriptor<ShpindexSyncedBook>())) ?? []
        let keyByBook = Dictionary(
            synced.compactMap { row in row.fingerprintKey.map { (row.bookId, $0) } }, uniquingKeysWith: { first, _ in first })
        var times: [String: [String: Date]] = [:]
        for (bookId, signals) in byBook {
            guard let key = keyByBook[bookId], let fingerprint = DocumentFingerprint(canonicalKey: key) else { continue }
            let rows = signals.compactMap { $0.row.flatMap { try? JSONSerialization.jsonObject(with: $0) } }
            guard !rows.isEmpty,
                  let body = try? JSONSerialization.data(withJSONObject: ["annotations": rows]),
                  let parsed = ShpindexTeamWire.annotations(from: body, fingerprintIsPDF: fingerprint.format == .pdf)
            else { continue }
            TeamUpdateNoteStore.standard.append(parsed.items, names: names, bookId: bookId)
            for item in parsed.items { if let date = item.serverCreatedAt ?? item.createdAt { times[bookId, default: [:]][item.id] = date } }
        }
        return times
    }

    /// "Sara added a note", "Sara and Ben added 3 notes and highlights".
    /// Names come from `/v1/team`; a teammate it does not know is "A teammate".
    static func teamNoteDetail(_ signals: [TeamNoteSignal], names: [String: String]) -> String {
        var who: [String] = []
        var unnamed = false
        for signal in signals {
            if let name = names[signal.userId] {
                if !who.contains(name) { who.append(name) }
            } else { unnamed = true }
        }
        let subject: String
        switch (who.count, unnamed) {
        case (0, _): subject = "A teammate"
        case (1, false): subject = who[0]
        case (2, false): subject = "\(who[0]) and \(who[1])"
        default:
            let others = who.count - 1 + (unnamed ? 1 : 0)
            subject = "\(who[0]) and \(others) other\(others == 1 ? "" : "s")"
        }
        let count = signals.count
        if count == 1 {
            return signals[0].kind == .note ? "\(subject) added a note" : "\(subject) highlighted a passage"
        }
        if signals.allSatisfy({ $0.kind == .note }) { return "\(subject) added \(count) notes" }
        if signals.allSatisfy({ $0.kind == .highlight }) { return "\(subject) highlighted \(count) passages" }
        return "\(subject) added \(count) notes and highlights"
    }

    private func localBookTitle(fingerprintKey: String, in context: ModelContext) -> String? {
        var descriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.fingerprintKey == fingerprintKey })
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor).first)?.title
    }

    // MARK: - Recording

    /// Records drafts. Position and highlight drafts need a book on this device to point at;
    /// a shared-book draft falls back to generic text when the feed gave no title.
    func recordUpdates(_ drafts: [UpdateDraft], now: Date = Date()) {
        let context = ModelContext(modelContainer)
        guard var existing = try? context.fetch(FetchDescriptor<UpdateEntry>()) else { return }
        let synced = (try? context.fetch(FetchDescriptor<ShpindexSyncedBook>())) ?? []
        let fingerprintByServerId = Dictionary(
            synced.compactMap { row in row.fingerprintKey.map { (row.bookId, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        var changed = false
        for draft in drafts where draft.kind.category.isEnabled() {
            let fingerprint = draft.fingerprintKey ?? draft.bookServerId.flatMap { fingerprintByServerId[$0] }
            var localTitle: String?
            if let fingerprint { localTitle = localBookTitle(fingerprintKey: fingerprint, in: context) }
            if draft.kind != .sharedBook, draft.kind != .syncProblem, localTitle == nil {
                if draft.kind == .teamAnnotations {
                    let reason = fingerprint == nil ? "book not linked here" : "linked book not in the library"
                    Self.teamNotesLogger.notice(
                        "Team notes dropped: book \(draft.bookServerId ?? "-", privacy: .public), \(reason, privacy: .public)"
                    )
                }
                continue
            }
            let title = draft.title ?? localTitle ?? "A new book"
            if let match = existing.first(where: { Self.continuesRow($0, draft: draft) }) {
                match.detail = draft.detail
                if let bookId = draft.bookServerId {
                    TeamUpdateNoteStore.standard.attach(
                        draft.noteIds, entryId: match.entryId.uuidString, bookId: bookId, session: draft.session)
                }
                match.title = title
                match.fingerprintKey = fingerprint ?? match.fingerprintKey
                if let session = draft.session {
                    // The same sitting goes on: the row moves up to the newest note's time and
                    // is unread again, whether or not it was read before.
                    match.createdAt = max(match.createdAt, session.last)
                    match.readAt = nil
                } else if draft.kind != .syncProblem {
                    match.createdAt = now
                }
            } else {
                let entry = UpdateEntry(
                    kind: draft.kind, bookServerId: draft.bookServerId, fingerprintKey: fingerprint,
                    title: title, detail: draft.detail, createdAt: draft.session?.last ?? now
                )
                context.insert(entry)
                existing.append(entry)
                if let bookId = draft.bookServerId {
                    TeamUpdateNoteStore.standard.attach(
                        draft.noteIds, entryId: entry.entryId.uuidString, bookId: bookId, session: draft.session)
                }
            }
            changed = true
        }
        guard changed else { return }
        prune(existing, now: now, in: context)
        if (try? context.save()) != nil { NotificationCenter.default.post(name: .updateCenterDidChange, object: nil) }
    }

    /// Whether `draft` belongs in `row`. A teammate draft joins the row of the same person's
    /// session it continues (any read state); every other kind keeps today's rule: the unread
    /// row of its kind and book, and a sync problem is one row however long it lasts.
    private static func continuesRow(_ row: UpdateEntry, draft: UpdateDraft) -> Bool {
        guard row.kind == draft.kind.rawValue, row.bookServerId == draft.bookServerId, !row.isDeleted else { return false }
        if let session = draft.session, let bookId = draft.bookServerId {
            guard let existing = TeamUpdateNoteStore.standard.session(bookId: bookId, entryId: row.entryId.uuidString)
            else { return false }
            return TeamNoteSessions.continues(
                existing: existing, first: session.first, last: session.last, userId: session.userId)
        }
        return row.readAt == nil || draft.kind == .syncProblem
    }

    private func prune(_ entries: [UpdateEntry], now: Date, in context: ModelContext) {
        let cutoff = now.addingTimeInterval(-Self.updateEntryMaxAge)
        var kept: [UpdateEntry] = []
        for entry in entries where !entry.isDeleted {
            if entry.createdAt < cutoff { context.delete(entry) } else { kept.append(entry) }
        }
        if kept.count > Self.updateEntryCap {
            for entry in kept.sorted(by: { $0.createdAt > $1.createdAt }).dropFirst(Self.updateEntryCap) {
                context.delete(entry)
            }
        }
    }

    // MARK: - Sync problems

    /// Records or refreshes the single sync-problem row. `createdAt` keeps the first failure time.
    func recordSyncProblem(pendingCount: Int, now: Date = Date()) {
        guard pendingCount > 0 else { return }
        let noun = pendingCount == 1 ? "change" : "changes"
        recordUpdates([UpdateDraft(
            kind: .syncProblem, bookServerId: nil, title: "Sync problem",
            detail: "\(pendingCount) \(noun) waiting, server unreachable"
        )], now: now)
    }

    func clearSyncProblems() {
        let context = ModelContext(modelContainer)
        let kind = UpdateEntryKind.syncProblem.rawValue
        guard let rows = try? context.fetch(FetchDescriptor<UpdateEntry>(predicate: #Predicate { $0.kind == kind })),
              !rows.isEmpty else { return }
        rows.forEach(context.delete)
        if (try? context.save()) != nil { NotificationCenter.default.post(name: .updateCenterDidChange, object: nil) }
    }

    // MARK: - Reading and managing

    func fetchUpdateEntries(now: Date = Date()) -> [UpdateEntryRecord] {
        regroupLegacyTeamRows()
        let context = ModelContext(modelContainer)
        guard let rows = try? context.fetch(FetchDescriptor<UpdateEntry>()) else { return [] }
        let before = rows.count
        prune(rows, now: now, in: context)
        if before != rows.count || context.hasChanges { try? context.save() }
        return rows.filter { !$0.isDeleted }
            .sorted { $0.createdAt > $1.createdAt }
            .compactMap { row in
                guard let kind = UpdateEntryKind(rawValue: row.kind) else { return nil }
                return UpdateEntryRecord(
                    id: row.entryId, kind: kind, fingerprintKey: row.fingerprintKey, title: row.title,
                    detail: row.detail, createdAt: row.createdAt, isRead: row.readAt != nil,
                    bookServerId: row.bookServerId,
                    team: kind == .teamAnnotations
                        ? row.bookServerId.flatMap {
                            TeamUpdateNoteStore.standard.summary(bookId: $0, entryId: row.entryId.uuidString)
                        } : nil
                )
            }
    }

    static let regroupDefaultsKey = "updateCenter.teamSessionRegroup.v1"

    /// Task 0245, once: a teammate row made before sessions held whatever one pull brought.
    /// Its notes (still in the side store) are re-split into writing sessions, one row each,
    /// keeping the old row's read state. A row whose notes the store no longer has stays as it was.
    func regroupLegacyTeamRows(suiteName: String? = nil) {
        let defaults = suiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        guard !defaults.bool(forKey: Self.regroupDefaultsKey) else { return }
        let context = ModelContext(modelContainer)
        guard let rows = try? context.fetch(FetchDescriptor<UpdateEntry>()) else { return }
        let store = TeamUpdateNoteStore.standard
        let teamKind = UpdateEntryKind.teamAnnotations.rawValue
        var changed = false
        for row in rows where row.kind == teamKind && !row.isDeleted {
            guard let bookId = row.bookServerId,
                  store.session(bookId: bookId, entryId: row.entryId.uuidString) == nil,
                  let stored = store.load(bookId: bookId, entryId: row.entryId.uuidString),
                  !stored.annotations.isEmpty else { continue }
            func created(_ note: TeammateAnnotation) -> Date { note.serverCreatedAt ?? note.createdAt ?? row.createdAt }
            var users: [String] = []
            for note in stored.annotations where !users.contains(note.userId) { users.append(note.userId) }
            for user in users {
                for run in TeamNoteSessions.split(stored.annotations.filter { $0.userId == user }, date: created) {
                    let times = run.map(created)
                    let entry = UpdateEntry(
                        kind: .teamAnnotations, bookServerId: bookId, fingerprintKey: row.fingerprintKey,
                        title: row.title,
                        detail: Self.teamNoteDetail(
                            run.map { TeamNoteSignal(userId: $0.userId, bookId: bookId, kind: $0.kind == .note ? .note : .highlight) },
                            names: stored.names),
                        createdAt: times.max() ?? row.createdAt)
                    entry.readAt = row.readAt
                    context.insert(entry)
                    store.attach(
                        run.map(\.id), entryId: entry.entryId.uuidString, bookId: bookId,
                        session: TeamSessionSpan(userId: user, first: times.min() ?? row.createdAt, last: times.max() ?? row.createdAt))
                }
            }
            context.delete(row)
            changed = true
        }
        if changed {
            guard (try? context.save()) != nil else { return }
            NotificationCenter.default.post(name: .updateCenterDidChange, object: nil)
        }
        defaults.set(true, forKey: Self.regroupDefaultsKey)
    }

    func unreadUpdateCount() -> Int {
        let context = ModelContext(modelContainer)
        return (try? context.fetchCount(FetchDescriptor<UpdateEntry>(predicate: #Predicate { $0.readAt == nil }))) ?? 0
    }

    func markAllUpdatesRead(now: Date = Date()) {
        let context = ModelContext(modelContainer)
        guard let rows = try? context.fetch(FetchDescriptor<UpdateEntry>(predicate: #Predicate { $0.readAt == nil })),
              !rows.isEmpty else { return }
        for row in rows { row.readAt = now }
        if (try? context.save()) != nil { NotificationCenter.default.post(name: .updateCenterDidChange, object: nil) }
    }

    func markUpdateRead(id: UUID, now: Date = Date()) {
        let context = ModelContext(modelContainer)
        guard let row = try? context.fetch(FetchDescriptor<UpdateEntry>(predicate: #Predicate { $0.entryId == id })).first,
              row.readAt == nil else { return }
        row.readAt = now
        if (try? context.save()) != nil { NotificationCenter.default.post(name: .updateCenterDidChange, object: nil) }
    }

    /// Sign-out: another account must never see this one's entries.
    func deleteAllUpdateEntries() {
        TeamUpdateNoteStore.standard.clearAll()
        let context = ModelContext(modelContainer)
        guard let rows = try? context.fetch(FetchDescriptor<UpdateEntry>()), !rows.isEmpty else { return }
        rows.forEach(context.delete)
        if (try? context.save()) != nil { NotificationCenter.default.post(name: .updateCenterDidChange, object: nil) }
    }
}
