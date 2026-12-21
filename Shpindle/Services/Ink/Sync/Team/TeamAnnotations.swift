// Purpose: Teammate annotations (task 0099, 0016 scope 3): wire parsing of
// `GET /v1/books/{id}/team/annotations`, the display policy (solo, setting off,
// unknown teammate) and the on-disk last-known cache. Read-only values: nothing
// here touches SwiftData, the user's own annotation store, the sync feed or the
// push queue.
//
// @coordinates-with: ShpindexTeamPresence.swift, ShpindexTeamPresenceModel.swift,
//   TeamPresenceController.swift, ReadiumDecorationHighlightAdapter+Teammates.swift,
//   PDFTeammateAnnotationRenderer.swift

import Foundation

/// One teammate highlight or note, as the server reported it.
struct TeammateAnnotation: Sendable, Equatable, Identifiable, Codable {
    enum Kind: String, Sendable, Codable { case highlight, note }

    let id: String
    let userId: String
    let kind: Kind
    /// The quoted text (`locator.text.highlight`).
    let quote: String
    let note: String?
    /// EPUB spine href (nil for PDF).
    let href: String?
    let progression: Double?
    let totalProgression: Double?
    /// 0-based PDF page (nil for EPUB).
    let page: Int?
    let textBefore: String?
    let textAfter: String?
    /// Task 0227: the root this annotation answers. Optional with a default so
    /// caches written before it still decode.
    var replyTo: AnnotationReplyTo? = nil
    /// `client_created_at`, else `created_at`: orders a thread's replies.
    var createdAt: Date? = nil
    /// Task 0245: the server's `created_at` (client time only if the row has none). Update-center
    /// sessions and the 30-day prune use this; a note written offline keeps an old `createdAt`.
    var serverCreatedAt: Date? = nil
    /// The highlight colour name, copied onto a reply.
    var color: String? = nil
}

/// A teammate annotation joined with its author. This is all the reader renders.
struct TeammateAnnotationDisplay: Sendable, Equatable, Identifiable {
    let annotation: TeammateAnnotation
    let member: TeamMember
    var id: String { annotation.id }
    /// Decoration / lookup id; never collides with a user's own highlight UUID string.
    var decorationId: String { Self.decorationPrefix + annotation.id }
    static let decorationPrefix = "team:"
}

extension TeamPresenceSnapshot {
    /// Teammates' annotations by known members only, in reading order.
    var visibleAnnotations: [TeammateAnnotationDisplay] {
        let byId = Dictionary(members.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return annotations.compactMap { annotation in
            byId[annotation.userId].map { TeammateAnnotationDisplay(annotation: annotation, member: $0) }
        }
    }
}

enum TeammateAnnotationPolicy {
    /// What the reader draws. Empty when the setting is off, the user is solo or
    /// the book has no teammate annotations.
    static func displays(for snapshot: TeamPresenceSnapshot, enabled: Bool) -> [TeammateAnnotationDisplay] {
        guard enabled else { return [] }
        return snapshot.visibleAnnotations
    }
}

// MARK: - Wire parsing (untrusted server JSON: bounded, no force unwraps)

extension ShpindexTeamWire {
    /// Cap on annotations kept per book, across kinds and pages (and per response page).
    static let maxAnnotations = 500
    static let maxQuoteBytes = 4 * 1024
    static let maxNoteBytes = 16 * 1024
    static let maxAnnotationPages = 4

    /// Parses one `team/annotations` page. Keeps highlights and notes that can be
    /// drawn (a quote, plus a spine href or PDF page). `nil` when the body is not
    /// the expected shape.
    static func annotations(from data: Data, fingerprintIsPDF: Bool) -> (items: [TeammateAnnotation], next: String?)? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rows = root["annotations"] as? [[String: Any]] else { return nil }
        let items = rows.prefix(maxAnnotations).compactMap { annotation(from: $0, isPDF: fingerprintIsPDF) }
        let next = (root["next_page_token"] as? String).flatMap { $0.isEmpty || $0.utf8.count > 1024 ? nil : $0 }
        return (items, next)
    }

    /// Pages through every kind, stopping at `maxAnnotationPages` pages per kind and at
    /// `maxAnnotations` in total across kinds and pages. Sorted by position in the book.
    static func collectAnnotations(
        page: @Sendable (_ kind: String, _ token: String?) async throws -> (items: [TeammateAnnotation], next: String?)
    ) async throws -> [TeammateAnnotation] {
        var all: [TeammateAnnotation] = []
        for kind in ["highlight", "note"] {
            var token: String?
            for _ in 0..<maxAnnotationPages {
                guard all.count < maxAnnotations else { break }
                let result = try await page(kind, token)
                all += result.items.prefix(maxAnnotations - all.count)
                guard let next = result.next else { break }
                token = next
            }
        }
        return all.sorted { ($0.totalProgression ?? 2, $0.id) < ($1.totalProgression ?? 2, $1.id) }
    }

    private static func annotation(from row: [String: Any], isPDF: Bool) -> TeammateAnnotation? {
        guard let id = row["id"] as? String, !id.isEmpty, id.utf8.count <= 128,
              let userId = row["user_id"] as? String, !userId.isEmpty, userId.utf8.count <= 128,
              let kind = (row["kind"] as? String).flatMap(TeammateAnnotation.Kind.init(rawValue:)),
              let locator = row["locator"] as? [String: Any] else { return nil }
        let text = locator["text"] as? [String: Any] ?? [:]
        func clipped(_ value: Any?, _ limit: Int) -> String? {
            guard let string = value as? String else { return nil }
            return string.utf8.count <= limit ? string : String(string.prefix(limit / 4))
        }
        guard let quote = clipped(text["highlight"], maxQuoteBytes),
              !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let locations = locator["locations"] as? [String: Any] ?? [:]
        func unit(_ value: Any?) -> Double? {
            guard !(value is Bool), let number = (value as? NSNumber)?.doubleValue,
                  number.isFinite, (0...1).contains(number) else { return nil }
            return number
        }
        var href: String?
        var page: Int?
        if isPDF {
            if let position = locations["position"] as? NSNumber, !(locations["position"] is Bool),
               position.intValue >= 1, position.intValue < 100_000 {
                page = position.intValue - 1
            } else if let fragments = locations["fragments"] as? [String],
                      let fragment = fragments.first(where: { $0.hasPrefix("page=") }),
                      let number = Int(fragment.dropFirst(5)), number >= 1, number < 100_000 {
                page = number - 1
            }
            guard page != nil else { return nil }
        } else {
            guard var raw = locator["href"] as? String else { return nil }
            while raw.hasPrefix("/") { raw.removeFirst() }
            guard !raw.isEmpty, raw.utf8.count <= 2048, !raw.contains("..") else { return nil }
            href = raw
        }
        let noteText = clipped(row["note"], maxNoteBytes).flatMap { $0.isEmpty ? nil : $0 }
        return TeammateAnnotation(
            id: id, userId: userId, kind: kind, quote: quote, note: noteText, href: href,
            progression: unit(locations["progression"]),
            totalProgression: unit(row["total_progression"]) ?? unit(locations["totalProgression"]),
            page: page, textBefore: clipped(text["before"], 1024), textAfter: clipped(text["after"], 1024),
            replyTo: AnnotationReplyTo(wire: row["reply_to"]),
            createdAt: ShpindexWireDate.parse(row["client_created_at"] as? String)
                ?? ShpindexWireDate.parse(row["created_at"] as? String),
            serverCreatedAt: ShpindexWireDate.parse(row["created_at"] as? String)
                ?? ShpindexWireDate.parse(row["client_created_at"] as? String),
            color: clipped(row["color"], 32).flatMap { $0.isEmpty ? nil : $0 })
    }
}

// MARK: - Last-known cache (survives relaunch; offline shows it with no error UI)

struct TeamAnnotationCache: Sendable {
    struct Entry: Codable, Sendable, Equatable {
        var members: [TeamMember]
        var annotations: [TeammateAnnotation]
        /// Task 0227: the signed-in user's own team row. Optional so older caches decode.
        var current: TeamMember? = nil
    }

    static let maxFileBytes = 4 * 1024 * 1024
    let directory: URL

    static var standard: TeamAnnotationCache {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return TeamAnnotationCache(directory: base.appendingPathComponent("TeamAnnotations", isDirectory: true))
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

    func clear(bookId: String) {
        try? FileManager.default.removeItem(at: file(for: bookId))
    }

    func save(_ entry: Entry, bookId: String) {
        guard let data = try? JSONEncoder().encode(entry), data.count <= Self.maxFileBytes else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file(for: bookId), options: .atomic)
    }
}
