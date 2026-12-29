// Purpose: Highlight, note and bookmark sync types for Shpindex (task 0095):
// Readium locator encoding per booksync §6 (EPUB `text.highlight`, closest form
// for PDF pages), pulled `annotation` rows (§7.2), push records and outcomes
// (§7.3), Copy Logs counts, and the persistence seam the sync client uses.
//
// @coordinates-with: PersistenceActor+ShpindexAnnotations.swift,
//   ShpindexInkSyncClient+Annotations.swift, ShpindexAnnotationState.swift

import Foundation
import os

extension Notification.Name {
    /// Posted after a local highlight, note or bookmark change was queued for push.
    static let shpindexAnnotationDidChange = Notification.Name("shpindex.annotationDidChange")
}

/// The annotation kinds this client syncs besides ink.
enum ShpindexAnnotationKind: String, Sendable, CaseIterable {
    case highlight, note, bookmark

    /// Mutable wire fields per kind (booksync §5).
    var mutableFields: [String] {
        switch self {
        case .highlight: ["color", "note"]
        case .note: ["note"]
        case .bookmark: ["title"]
        }
    }
}

// MARK: - Locator (§6)

enum ShpindexAnnotationLocator {
    static let maxLocatorBytes = 16 * 1024
    static let maxTextBytes = 4 * 1024
    static let maxClientDataBytes = 16 * 1024
    /// Key of this app's entry in `client_data`. Annotations already on Shpindex
    /// carry it, so it keeps the pre-rebrand name (task 0117).
    static let clientDataKey = "vreader"
    /// The most a client pushes (booksync §5).
    static let maxNoteBytes = 64 * 1024
    /// The most a server-merged note may hold (§8): two devices' notes joined can
    /// pass `maxNoteBytes`. Pulled notes up to this size are applied whole.
    static let maxMergedNoteBytes = 128 * 1024
    /// The spec has no PDF locator form. PDF annotations use Readium's PDF
    /// convention with a fixed href: `locations.position` is the 1-based page.
    static let pdfHref = "publication.pdf"

    /// Encodes a local locator as Readium Locator JSON the server accepts, or nil
    /// when it cannot be expressed (no href for a reflowable book, unsafe href).
    static func encode(
        _ locator: Locator, quote: String?, opfDirectory: String? = nil, containerEntries: Set<String> = []
    ) -> Data? {
        var object: [String: Any] = [:]
        var locations: [String: Any] = [:]
        if let total = unit(locator.totalProgression) { locations["totalProgression"] = total }

        if locator.bookFingerprint.format == .pdf {
            object["href"] = pdfHref
            object["type"] = "application/pdf"
            if let page = locator.page, page >= 0, page < Int(Int32.max) {
                locations["position"] = page + 1
                locations["fragments"] = ["page=\(page + 1)"]
            }
        } else {
            guard var href = locator.href else { return nil }
            while href.hasPrefix("/") { href.removeFirst() }
            href = containerRelativeHref(href, opfDirectory: opfDirectory, containerEntries: containerEntries)
            guard isSafeHref(href) else { return nil }
            object["href"] = href
            object["type"] = "application/xhtml+xml"
            if let progression = unit(locator.progression) { locations["progression"] = progression }
        }
        object["locations"] = locations

        var text: [String: String] = [:]
        // An empty quote is omitted, never sent as "".
        if let highlight = [quote, locator.textQuote].lazy.compactMap({ $0 }).first(where: { !$0.isEmpty }) {
            text["highlight"] = truncated(highlight)
        }
        if let before = locator.textContextBefore, !before.isEmpty { text["before"] = truncated(before) }
        if let after = locator.textContextAfter, !after.isEmpty { text["after"] = truncated(after) }
        if !text.isEmpty { object["text"] = text }

        if let data = serialize(object), data.count <= maxLocatorBytes { return data }
        // Too big: keep only the highlight quote.
        object["text"] = text["highlight"].map { ["highlight": $0] }
        guard let data = serialize(object), data.count <= maxLocatorBytes else { return nil }
        return data
    }

    /// Legacy EPUB hrefs are relative to the OPF; the wire form is relative to the
    /// container root (§16.12). Hrefs already under the OPF directory, or with no known
    /// OPF directory, are left alone. With the book's `containerEntries`, an href that
    /// names a file at the container root (outside the OPF directory) is also left
    /// alone unless the OPF-relative reading names a file too (task 0100). Pulled hrefs
    /// are already container-relative, which is what the reader matches, so pull needs
    /// no inverse.
    static func containerRelativeHref(
        _ href: String, opfDirectory: String?, containerEntries: Set<String> = []
    ) -> String {
        guard var dir = opfDirectory else { return href }
        while dir.hasSuffix("/") { dir.removeLast() }
        guard !dir.isEmpty, !href.hasPrefix(dir + "/") else { return href }
        var parts: [Substring] = []
        for part in (dir + "/" + href).split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                guard !parts.isEmpty else { return href }
                parts.removeLast()
            } else {
                parts.append(part)
            }
        }
        let resolved = parts.joined(separator: "/")
        if !containerEntries.isEmpty, !names(resolved, in: containerEntries), names(href, in: containerEntries) {
            return href
        }
        return resolved
    }

    /// Whether `href` (fragment and query dropped, percent-decoded) is an entry path.
    private static func names(_ href: String, in entries: Set<String>) -> Bool {
        let path = String(href.prefix { $0 != "#" && $0 != "?" })
        return entries.contains(path) || (path.removingPercentEncoding.map(entries.contains) ?? false)
    }

    /// The OPF's directory ("" at the root) from META-INF/container.xml.
    static func opfDirectory(containerXML: Data) -> String? {
        guard let path = try? EPUBParser.parseContainerXML(containerXML) else { return nil }
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    /// The text a highlight pushes: selected text, else the locator's quote, else nil.
    /// Anchors carry no text, so nothing more can be derived from them.
    static func highlightText(selectedText: String, locator: Locator, anchor: AnnotationAnchor?) -> String? {
        if !selectedText.isEmpty { return selectedText }
        if let quote = locator.textQuote, !quote.isEmpty { return quote }
        return nil
    }

    /// Decodes a server locator into a local one for `fingerprint`'s book.
    static func decode(_ data: Data, fingerprint: DocumentFingerprint) -> Locator? {
        guard data.count <= maxLocatorBytes * 2,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let locations = object["locations"] as? [String: Any] ?? [:]
        let text = object["text"] as? [String: Any] ?? [:]
        func string(_ key: String) -> String? {
            (text[key] as? String).map { String($0.prefix(maxTextBytes)) }
        }
        let total = unit(locations["totalProgression"])
        if fingerprint.format == .pdf {
            var page: Int?
            if let position = locations["position"] as? NSNumber, !(locations["position"] is Bool) {
                page = position.intValue - 1
            } else if let fragments = locations["fragments"] as? [String],
                      let fragment = fragments.first(where: { $0.hasPrefix("page=") }),
                      let number = Int(fragment.dropFirst(5)) {
                page = number - 1
            }
            guard let page, page >= 0 else { return nil }
            return Locator.validated(
                bookFingerprint: fingerprint, totalProgression: total, page: page,
                textQuote: string("highlight")
            )
        }
        guard var href = object["href"] as? String else { return nil }
        while href.hasPrefix("/") { href.removeFirst() }
        guard isSafeHref(href) else { return nil }
        return Locator.validated(
            bookFingerprint: fingerprint, href: href, progression: unit(locations["progression"]),
            totalProgression: total, textQuote: string("highlight"),
            textContextBefore: string("before"), textContextAfter: string("after")
        )
    }

    /// `client_data` carrying this app's exact anchor, or nil when absent or too big.
    static func clientData(anchor: AnnotationAnchor?) -> Any? {
        guard let anchor, let data = try? JSONEncoder().encode(anchor),
              let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let object: [String: Any] = [clientDataKey: ["anchor": json]]
        guard let encoded = serialize(object), encoded.count <= maxClientDataBytes else { return nil }
        return object
    }

    static func anchor(fromClientData value: Any?) -> AnnotationAnchor? {
        guard let object = value as? [String: Any], let ours = object[clientDataKey] as? [String: Any],
              let anchor = ours["anchor"],
              let data = try? JSONSerialization.data(withJSONObject: anchor),
              data.count <= maxClientDataBytes else { return nil }
        return try? JSONDecoder().decode(AnnotationAnchor.self, from: data)
    }

    /// Cuts `string` to at most `maxTextBytes` UTF-8 bytes on a character boundary.
    static func truncated(_ string: String, maxBytes: Int = maxTextBytes) -> String {
        guard string.utf8.count > maxBytes else { return string }
        var result = ""
        var bytes = 0
        for character in string {
            let size = String(character).utf8.count
            if bytes + size > maxBytes { break }
            result.append(character)
            bytes += size
        }
        return result
    }

    private static func isSafeHref(_ href: String) -> Bool {
        guard !href.isEmpty, href.count <= 2048, !href.contains("\\"),
              !href.unicodeScalars.contains(where: { $0.value < 32 }) else { return false }
        let path = href.removingPercentEncoding ?? href
        if path.hasPrefix("/") || path.split(separator: "/").contains("..") { return false }
        if let colon = href.firstIndex(of: ":") {
            let scheme = href[..<colon]
            if let first = scheme.first, first.isLetter,
               scheme.allSatisfy({ $0.isLetter || $0.isNumber || "+-.".contains($0) }) { return false }
        }
        return true
    }

    private static func unit(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, !(value is Bool) else { return nil }
        let double = number.doubleValue
        return double.isFinite && (0...1).contains(double) ? double : nil
    }

    private static func unit(_ value: Double?) -> Double? {
        guard let value, value.isFinite, (0...1).contains(value) else { return nil }
        return value
    }

    static func serialize(_ object: Any) -> Data? {
        guard JSONSerialization.isValidJSONObject(object) else { return nil }
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}

/// What a claim needs from an imported EPUB to send container-relative hrefs.
struct ShpindexEPUBContainerInfo: Sendable, Equatable {
    /// More entries than this (a hostile or unusual book) and none are kept: hrefs
    /// are then converted from the OPF directory alone, as before task 0100.
    static let maxEntries = 20_000

    /// The OPF's directory ("" at the root), or nil when container.xml did not parse.
    var opfDirectory: String?
    /// File paths in the zip, or empty when unknown.
    var entries: Set<String> = []

    static func bounded<S: Sequence>(_ paths: S) -> Set<String> where S.Element == String {
        var result: Set<String> = []
        for path in paths {
            if result.count >= maxEntries {
                logger.warning("EPUB container has more than \(maxEntries, privacy: .public) entries; dropped all, hrefs convert from the OPF directory")
                return []
            }
            if path.utf8.count <= 2048 { result.insert(path) }
        }
        return result
    }

    private static let logger = TailLogger(subsystem: "com.elialbert.shpindle", category: "ShpindexAnnotationSync")
}

// MARK: - Pulled rows (§7.2)

/// A highlight, note or bookmark row (or an annotation tombstone) from the feed.
struct ShpindexPulledAnnotation: Sendable, Equatable {
    static let maxPayloadBytes = 256 * 1024

    let id: UUID
    let rev: Int64
    let deleted: Bool
    let bookId: String?
    /// nil for tombstones, which carry no kind.
    let kind: ShpindexAnnotationKind?
    /// The row's `data` object as JSON (live rows only).
    let payload: Data?
}

extension ShpindexSyncChangeItem {
    /// A highlight/note/bookmark row or any annotation tombstone; nil for ink and other types.
    func toPulledAnnotation() -> ShpindexPulledAnnotation? {
        guard type == "annotation", let uuid = UUID(uuidString: id) else { return nil }
        var bookId: String?
        if case .object(let dict) = data, case .string(let book) = dict["book_id"] { bookId = book }
        if deleted {
            return ShpindexPulledAnnotation(id: uuid, rev: rev, deleted: true, bookId: bookId, kind: nil, payload: nil)
        }
        guard case .object(let dict) = data, case .string(let raw) = dict["kind"],
              let kind = ShpindexAnnotationKind(rawValue: raw),
              let payload = try? JSONEncoder().encode(data),
              payload.count <= ShpindexPulledAnnotation.maxPayloadBytes else { return nil }
        return ShpindexPulledAnnotation(id: uuid, rev: rev, deleted: false, bookId: bookId, kind: kind, payload: payload)
    }
}

/// Field values read from a pulled payload. `has*` tells a present null from an absent key.
struct ShpindexAnnotationFields {
    var locator: Data?
    var color: String?
    var note: String?
    var hasNote = false
    /// Set when the server note exceeds the merged-note limit (§8); `note` is then
    /// nil and unused.
    var oversizedNoteBytes: Int?
    /// Set when the server note is over the push limit but within the merged-note
    /// limit: it is applied, with a warning.
    var largeNoteBytes: Int?
    var title: String?
    var hasTitle = false
    var fileSha256: String?
    var anchor: AnnotationAnchor?
    var clientCreatedAt: Date?
    /// Task 0227: the root a reply answers; nil when absent, null or malformed.
    var replyTo: AnnotationReplyTo?

    init?(payload: Data?) {
        guard let payload, let object = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] else {
            return nil
        }
        if let locator = object["locator"] as? [String: Any] {
            self.locator = ShpindexAnnotationLocator.serialize(locator)
        }
        color = (object["color"] as? String).map { String($0.prefix(32)) }
        if object.keys.contains("note") {
            hasNote = true
            if let raw = object["note"] as? String {
                let bytes = raw.utf8.count
                if bytes > ShpindexAnnotationLocator.maxMergedNoteBytes {
                    oversizedNoteBytes = bytes
                } else {
                    if bytes > ShpindexAnnotationLocator.maxNoteBytes { largeNoteBytes = bytes }
                    note = raw
                }
            }
        }
        if object.keys.contains("title") {
            hasTitle = true
            title = (object["title"] as? String).map { String($0.prefix(1024)) }
        }
        fileSha256 = (object["file_sha256"] as? String).map { String($0.prefix(64)) }
        anchor = ShpindexAnnotationLocator.anchor(fromClientData: object["client_data"])
        clientCreatedAt = ShpindexWireDate.parse(object["client_created_at"] as? String)
        replyTo = AnnotationReplyTo(wire: object["reply_to"])
    }
}

// MARK: - Push (§7.3)

/// One claimed op: the frozen JSON body and what it targets.
struct ShpindexAnnotationPushRecord: Sendable, Equatable {
    let opId: UUID
    let annotationId: UUID
    let kind: ShpindexAnnotationKind
    let isDelete: Bool
    let body: Data
}

struct ShpindexAnnotationPushOutcome: Sendable {
    let opId: UUID
    let annotationId: UUID
    let status: String
    let rev: Int64?
    let bookId: String?
    let entity: ShpindexPulledAnnotation?
}

/// Per-kind counts for Copy Logs and tests.
struct ShpindexAnnotationKindCounts: Sendable, Equatable {
    var highlights = 0, notes = 0, bookmarks = 0, deleted = 0

    mutating func add(_ kind: ShpindexAnnotationKind?, deleted isDelete: Bool) {
        if isDelete { deleted += 1; return }
        switch kind {
        case .highlight: highlights += 1
        case .note: notes += 1
        case .bookmark: bookmarks += 1
        case nil: break
        }
    }

    var total: Int { highlights + notes + bookmarks + deleted }

    var logDescription: String {
        "highlights \(highlights), notes \(notes), bookmarks \(bookmarks), deletes \(deleted)"
    }
}

struct ShpindexAnnotationPushSummary: Sendable, Equatable {
    /// Annotations queued by this sync's backfill, or nil when backfill had already run.
    var backfilled: Int?
    var sent = ShpindexAnnotationKindCounts()
    var applied = 0, merged = 0, conflict = 0, gone = 0, rejected = 0, retry = 0
}

/// What is still waiting to be pushed, for Copy Logs.
struct ShpindexAnnotationQueueCounts: Sendable, Equatable {
    var pending = 0
    var waitingForBook = 0
}

/// Highlight, note and bookmark sync storage. Separate from `InkPersisting` so
/// ink test doubles need not implement it; reached with `store as? any …`.
protocol ShpindexAnnotationPersisting: Sendable {
    /// Queues this device's existing annotations once per account. Returns the
    /// number queued, or nil when backfill already ran for the account.
    func backfillAnnotationsIfNeeded() async throws -> Int?
    /// Pending ops for linked books, marked in flight (§16.2). Skips `excluding`.
    func claimAnnotationOpsForPush(
        excluding: Set<UUID>, maxCount: Int, maxBytes: Int
    ) async throws -> [ShpindexAnnotationPushRecord]
    func applyAnnotationPushOutcomes(_ outcomes: [ShpindexAnnotationPushOutcome]) async throws
    func annotationQueueCounts() async throws -> ShpindexAnnotationQueueCounts
}
