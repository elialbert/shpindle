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
    private static let teamNotesLogger = Logger(subsystem: "com.elialbert.shpindle", category: "UpdateCenter")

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

    /// One draft per book that got new teammate highlights or notes (task 0236).
    /// Books this device lacks are dropped later by `recordUpdates`.
    func teamNoteDrafts(_ signals: [TeamNoteSignal], names: [String: String]) -> [UpdateDraft] {
        guard UpdateCategory.teammates.isEnabled(), !signals.isEmpty else { return [] }
        var order: [String] = []
        var byBook: [String: [TeamNoteSignal]] = [:]
        for signal in signals {
            if byBook[signal.bookId] == nil { order.append(signal.bookId) }
            byBook[signal.bookId, default: []].append(signal)
        }
        rememberTeamNotes(byBook, names: names)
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
            drafts.append(UpdateDraft(
                kind: .teamAnnotations, bookServerId: bookId,
                detail: Self.teamNoteDetail(news, names: names),
                noteIds: news.compactMap(\.annotationId)
            ))
        }
        return drafts
    }

    /// Keeps the notes behind each row (what the expanded row lists) in the side store,
    /// parsed the way the reader parses them. The store holds only what the list needs.
    private func rememberTeamNotes(_ byBook: [String: [TeamNoteSignal]], names: [String: String]) {
        let context = ModelContext(modelContainer)
        let synced = (try? context.fetch(FetchDescriptor<ShpindexSyncedBook>())) ?? []
        let keyByBook = Dictionary(
            synced.compactMap { row in row.fingerprintKey.map { (row.bookId, $0) } }, uniquingKeysWith: { first, _ in first })
        for (bookId, signals) in byBook {
            guard let key = keyByBook[bookId], let fingerprint = DocumentFingerprint(canonicalKey: key) else { continue }
            let rows = signals.compactMap { $0.row.flatMap { try? JSONSerialization.jsonObject(with: $0) } }
            guard !rows.isEmpty,
                  let body = try? JSONSerialization.data(withJSONObject: ["annotations": rows]),
                  let parsed = ShpindexTeamWire.annotations(from: body, fingerprintIsPDF: fingerprint.format == .pdf)
            else { continue }
            TeamUpdateNoteStore.standard.append(parsed.items, names: names, bookId: bookId)
        }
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
            if let match = existing.first(where: {
                $0.kind == draft.kind.rawValue && $0.bookServerId == draft.bookServerId
                    // A sync problem is one row for as long as it lasts, read or not, so retries
                    // refresh it instead of piling up; other kinds start a new row once read.
                    && ($0.readAt == nil || draft.kind == .syncProblem)
            }) {
                match.detail = draft.detail
                if let bookId = draft.bookServerId {
                    TeamUpdateNoteStore.standard.attach(draft.noteIds, entryId: match.entryId.uuidString, bookId: bookId)
                }
                match.title = title
                match.fingerprintKey = fingerprint ?? match.fingerprintKey
                if draft.kind != .syncProblem { match.createdAt = now }
            } else {
                let entry = UpdateEntry(
                    kind: draft.kind, bookServerId: draft.bookServerId, fingerprintKey: fingerprint,
                    title: title, detail: draft.detail, createdAt: now
                )
                context.insert(entry)
                existing.append(entry)
                if let bookId = draft.bookServerId {
                    TeamUpdateNoteStore.standard.attach(draft.noteIds, entryId: entry.entryId.uuidString, bookId: bookId)
                }
            }
            changed = true
        }
        guard changed else { return }
        prune(existing, now: now, in: context)
        if (try? context.save()) != nil { NotificationCenter.default.post(name: .updateCenterDidChange, object: nil) }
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
                    bookServerId: row.bookServerId
                )
            }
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
