// Purpose: Task 0236 — the teammate notes behind an update-center row, so the row can list
// them (behind the same spoiler split as the Annotations sheet). A small on-disk cache per
// book: the same value types and file rules as `TeamAnnotationCache`, never SwiftData, and
// nothing the sync feed or the push queue reads.
//
// Bounded: at most `maxPerBook` notes per book (the newest kept), files at most
// `maxFileBytes`. Losing the cache only means the row lists nothing.
//
// @coordinates-with: TeamAnnotations.swift, PersistenceActor+UpdateCenter.swift,
//   UpdateCenterView.swift, UpdateCenterTeamNotesList.swift

import Foundation

/// Task 0245: one teammate's run of notes in one book, by the notes' own created times.
struct TeamSessionSpan: Sendable, Equatable, Codable {
    let userId: String
    let first: Date
    let last: Date
}

struct TeamUpdateNoteStore: Sendable {
    struct Entry: Codable, Sendable, Equatable {
        var annotations: [TeammateAnnotation]
        /// Lowercased server user id to username, as `/v1/team` named them.
        var names: [String: String]
        /// Annotation ids already announced in an update row (oldest first, bounded), so an
        /// edit of an announced note is never announced again as new.
        var announced: [String] = []
        /// The notes behind each update row: update-entry id to annotation ids (oldest first).
        var lists: [List] = []

        struct List: Codable, Sendable, Equatable {
            var entryId: String
            var ids: [String]
            /// Task 0245: the writing session behind the row: one teammate, and the span of
            /// the notes' own created times. Nil on rows made before sessions existed.
            var userId: String? = nil
            var first: Date? = nil
            var last: Date? = nil
        }

        init(annotations: [TeammateAnnotation], names: [String: String]) {
            self.annotations = annotations
            self.names = names
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            annotations = try c.decode([TeammateAnnotation].self, forKey: .annotations)
            names = try c.decode([String: String].self, forKey: .names)
            announced = try c.decodeIfPresent([String].self, forKey: .announced) ?? []
            lists = try c.decodeIfPresent([List].self, forKey: .lists) ?? []
        }
    }

    static let maxPerBook = 100
    static let maxAnnounced = 500
    static let maxLists = 50
    static let maxFileBytes = 2 * 1024 * 1024
    let directory: URL

    static var standard: TeamUpdateNoteStore {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return TeamUpdateNoteStore(directory: base.appendingPathComponent("TeamUpdateNotes", isDirectory: true))
    }

    private func file(for bookId: String) -> URL {
        let safe = String(bookId.unicodeScalars.map { scalar in
            CharacterSet.alphanumerics.contains(scalar) || scalar == "-" ? Character(scalar) : "_"
        }.prefix(128))
        return directory.appendingPathComponent("\(safe).json")
    }

    func load(bookId: String) -> Entry? {
        let url = file(for: bookId)
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= Self.maxFileBytes,
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Entry.self, from: data)
    }

    /// Adds notes (an edited note replaces its earlier copy), keeping the newest `maxPerBook`.
    func append(_ new: [TeammateAnnotation], names: [String: String], bookId: String) {
        guard !new.isEmpty else { return }
        var entry = load(bookId: bookId) ?? Entry(annotations: [], names: [:])
        let replaced = Set(new.map(\.id))
        entry.annotations.removeAll { replaced.contains($0.id) }
        entry.annotations += new
        if entry.annotations.count > Self.maxPerBook {
            entry.annotations = Array(entry.annotations.suffix(Self.maxPerBook))
        }
        for (user, name) in names { entry.names[user] = name }
        save(entry, bookId: bookId)
    }

    private func save(_ entry: Entry, bookId: String) {
        guard let data = try? JSONEncoder().encode(entry), data.count <= Self.maxFileBytes else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file(for: bookId), options: .atomic)
    }

    /// The ids never announced before, which are now marked announced. A note announced once
    /// stays quiet when it is edited later, even while its `created_at` is inside the window.
    func claimUnannounced(_ ids: [String], bookId: String) -> Set<String> {
        guard !ids.isEmpty else { return [] }
        var entry = load(bookId: bookId) ?? Entry(annotations: [], names: [:])
        var seen = Set(entry.announced)
        var fresh = Set<String>()
        for id in ids where seen.insert(id).inserted {
            fresh.insert(id)
            entry.announced.append(id)
        }
        guard !fresh.isEmpty else { return [] }
        if entry.announced.count > Self.maxAnnounced { entry.announced = Array(entry.announced.suffix(Self.maxAnnounced)) }
        save(entry, bookId: bookId)
        return fresh
    }

    /// Ties announced notes to an update row. The same unread row keeps growing; a row made
    /// after the last was read starts a fresh list.
    func attach(_ ids: [String], entryId: String, bookId: String, session: TeamSessionSpan? = nil) {
        guard !ids.isEmpty else { return }
        var entry = load(bookId: bookId) ?? Entry(annotations: [], names: [:])
        if let index = entry.lists.firstIndex(where: { $0.entryId == entryId }) {
            let known = Set(entry.lists[index].ids)
            entry.lists[index].ids += ids.filter { !known.contains($0) }
            if let session {
                entry.lists[index].userId = session.userId
                entry.lists[index].first = min(entry.lists[index].first ?? session.first, session.first)
                entry.lists[index].last = max(entry.lists[index].last ?? session.last, session.last)
            }
        } else {
            entry.lists.append(Entry.List(
                entryId: entryId, ids: ids, userId: session?.userId, first: session?.first, last: session?.last))
            if entry.lists.count > Self.maxLists { entry.lists = Array(entry.lists.suffix(Self.maxLists)) }
        }
        save(entry, bookId: bookId)
    }

    /// The writing session behind a row (nil for a row made before sessions, or a lost cache).
    func session(bookId: String, entryId: String) -> TeamSessionSpan? {
        guard let list = load(bookId: bookId)?.lists.first(where: { $0.entryId == entryId }),
              let user = list.userId, let first = list.first, let last = list.last else { return nil }
        return TeamSessionSpan(userId: user, first: first, last: last)
    }

    /// What a row's header says: who, how many, what kind, and when (task 0245).
    func summary(bookId: String, entryId: String) -> TeamSessionSummary? {
        guard let entry = load(bookId: bookId),
              let list = entry.lists.first(where: { $0.entryId == entryId }),
              let user = list.userId, let first = list.first, let last = list.last else { return nil }
        let ids = Set(list.ids)
        let notes = entry.annotations.filter { ids.contains($0.id) }
        return TeamSessionSummary(
            userName: entry.names[user], count: list.ids.count,
            noteCount: notes.filter { $0.kind == .note }.count,
            highlightCount: notes.filter { $0.kind == .highlight }.count,
            first: first, last: last)
    }

    /// Only the notes tied to this update row.
    func load(bookId: String, entryId: String) -> Entry? {
        guard var entry = load(bookId: bookId) else { return nil }
        let ids = Set(entry.lists.first { $0.entryId == entryId }?.ids ?? [])
        entry.annotations = entry.annotations.filter { ids.contains($0.id) }
        return entry
    }

    /// Sign-out: another account must never see this one's notes.
    func clearAll() {
        try? FileManager.default.removeItem(at: directory)
    }
}
