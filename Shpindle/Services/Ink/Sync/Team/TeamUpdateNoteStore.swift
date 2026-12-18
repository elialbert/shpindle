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

struct TeamUpdateNoteStore: Sendable {
    struct Entry: Codable, Sendable, Equatable {
        var annotations: [TeammateAnnotation]
        /// Lowercased server user id to username, as `/v1/team` named them.
        var names: [String: String]
    }

    static let maxPerBook = 100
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
        guard let data = try? JSONEncoder().encode(entry), data.count <= Self.maxFileBytes else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file(for: bookId), options: .atomic)
    }

    /// Sign-out: another account must never see this one's notes.
    func clearAll() {
        try? FileManager.default.removeItem(at: directory)
    }
}
