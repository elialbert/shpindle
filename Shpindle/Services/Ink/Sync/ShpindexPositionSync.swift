// Purpose: Reading-position sync types for Shpindex (task 92): Readium locator
// normalization to the booksync §5 rules, the `position/set` push op (§7.3),
// pulled `position` rows (§7.2), and new-device restore selection.
//
// @coordinates-with: PersistenceActor+ShpindexPosition.swift,
//   ShpindexInkSyncClient+Positions.swift, ShpindexPositionState.swift

import Foundation
import ReadiumNavigator

extension Notification.Name {
    /// Posted after a local reading position was queued for push (debounced sync trigger).
    static let shpindexPositionDidChange = Notification.Name("shpindex.positionDidChange")
}

// MARK: - Locator normalization (§5)

enum ShpindexPositionLocator {
    static let maxLocatorBytes = 16 * 1024
    static let maxTextFieldBytes = 4 * 1024

    /// Normalizes a Readium Locator JSON object so the server accepts it:
    /// strips a leading "/" from `href`, rejects a scheme, drops invalid
    /// `locations` numbers and oversize `text.*`, and fills `totalProgression`
    /// from `fallbackTotalProgression` when missing. Returns nil when the
    /// locator cannot be made valid.
    static func normalize(_ data: Data, fallbackTotalProgression: Double? = nil) -> Data? {
        guard data.count <= maxLocatorBytes * 4,
              var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var href = object["href"] as? String else { return nil }
        while href.hasPrefix("/") { href.removeFirst() }
        guard !href.isEmpty, !hasScheme(href) else { return nil }
        object["href"] = href
        if let type = object["type"], !(type is String) { object["type"] = nil }

        var locations = object["locations"] as? [String: Any] ?? [:]
        for key in ["progression", "totalProgression"] {
            if let value = locations[key] {
                guard let number = unitNumber(value) else { locations[key] = nil; continue }
                locations[key] = number
            }
        }
        if locations["totalProgression"] == nil, let fallback = fallbackTotalProgression,
           fallback.isFinite, (0...1).contains(fallback) {
            locations["totalProgression"] = fallback
        }
        if let position = locations["position"] {
            if let number = position as? NSNumber, number.doubleValue == number.doubleValue.rounded(),
               number.doubleValue >= 1, number.doubleValue <= Double(Int32.max) {
                locations["position"] = number.intValue
            } else {
                locations["position"] = nil
            }
        }
        object["locations"] = locations

        if let text = object["text"] as? [String: Any] {
            let kept = text.compactMapValues { value -> String? in
                guard let string = value as? String, string.utf8.count <= maxTextFieldBytes else { return nil }
                return string
            }
            object["text"] = kept.isEmpty ? nil : kept
        } else {
            object["text"] = nil
        }

        guard let normalized = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              normalized.count <= maxLocatorBytes else { return nil }
        return normalized
    }

    /// The spec has no PDF locator form; PDF positions use Readium's PDF convention
    /// (as PDF annotations do): fixed href, 1-based `locations.position` page.
    static let pdfHref = "publication.pdf"

    /// A PDF position locator for a 0-based page index.
    static func pdfLocator(page: Int, totalProgression: Double?) -> Data? {
        guard page >= 0, page < Int(Int32.max) - 1 else { return nil }
        var locations: [String: Any] = ["position": page + 1, "fragments": ["page=\(page + 1)"]]
        if let totalProgression, totalProgression.isFinite, (0...1).contains(totalProgression) {
            locations["totalProgression"] = totalProgression
        }
        let object: [String: Any] = ["href": pdfHref, "type": "application/pdf", "locations": locations]
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// The 0-based PDF page of a position locator, from `locations.position` or a
    /// `page=N` fragment. Nil when neither is present.
    static func pdfPage(of data: Data?) -> Int? {
        guard let data,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let locations = object["locations"] as? [String: Any] else { return nil }
        if let position = locations["position"] as? NSNumber, !(locations["position"] is Bool),
           position.intValue >= 1 {
            return position.intValue - 1
        }
        if let fragments = locations["fragments"] as? [String],
           let fragment = fragments.first(where: { $0.hasPrefix("page=") }),
           let number = Int(fragment.dropFirst(5)), number >= 1 {
            return number - 1
        }
        return nil
    }

    static func summary(of data: Data?) -> (href: String, progression: Double?, totalProgression: Double?, position: Int?)? {
        guard let data,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let href = object["href"] as? String else { return nil }
        let locations = object["locations"] as? [String: Any]
        return (
            href,
            (locations?["progression"] as? NSNumber)?.doubleValue,
            (locations?["totalProgression"] as? NSNumber)?.doubleValue,
            (locations?["position"] as? NSNumber)?.intValue
        )
    }

    /// The valid content anchor (task 0173) a locator's JSON carries, if any.
    static func contentAnchor(of data: Data?) -> ContentAnchor? {
        guard let data,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let locations = object["locations"] as? [String: Any] else { return nil }
        return ContentAnchor(json: locations[ContentAnchor.key])
    }

    /// Two locators point at the same place. With a valid content anchor on
    /// both, the chapter and the anchor decide: the progression depends on the
    /// layout it was read in (task 0173). Otherwise the same href, progression
    /// and position.
    static func samePlace(_ lhs: Data?, _ rhs: Data?) -> Bool {
        guard let a = summary(of: lhs), let b = summary(of: rhs) else { return false }
        if let x = contentAnchor(of: lhs), let y = contentAnchor(of: rhs) {
            return a.href == b.href && x == y
        }
        func close(_ x: Double?, _ y: Double?) -> Bool {
            switch (x, y) {
            case (nil, nil): true
            case let (x?, y?): abs(x - y) < 0.000_001
            default: false
            }
        }
        return a.href == b.href && close(a.progression, b.progression) && a.position == b.position
    }

    /// Whether queuing `new` is redundant given what the server (or an unsent
    /// op) already holds as `existing` (task 0210). Same place skips the push,
    /// except an anchor upgrade: `new` carries a valid content anchor and
    /// `existing` has none, at the same place otherwise. That is pushed (once:
    /// after the echo both are anchored and equal). The reverse, an unanchored
    /// `new` over an anchored `existing`, is never pushed, so the anchor is not
    /// stripped. Not for the offer path, where an anchor-only difference is
    /// the same visible place (`samePlace`).
    static func isRedundantUpload(_ new: Data?, over existing: Data?) -> Bool {
        guard samePlace(new, existing) else { return false }
        let upgrade = contentAnchor(of: new) != nil && contentAnchor(of: existing) == nil
        return !upgrade
    }

    private static func unitNumber(_ value: Any) -> Double? {
        guard let number = value as? NSNumber, !(value is Bool) else { return nil }
        let double = number.doubleValue
        guard double.isFinite, (0...1).contains(double) else { return nil }
        return double
    }

    private static func hasScheme(_ href: String) -> Bool {
        guard let colon = href.firstIndex(of: ":") else { return false }
        let prefix = href[..<colon]
        guard let first = prefix.first, first.isLetter else { return false }
        return prefix.allSatisfy { $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }
    }
}

// MARK: - Records

/// A pending `position/set` op as pushed to `POST /v1/sync/push`.
struct ShpindexPositionPushRecord: Sendable, Equatable {
    let opId: UUID
    let bookId: String
    let baseRev: Int64
    let locatorData: Data
    let fileSha256: String?
    let clientTime: Date
}

/// A `position` row from `GET /v1/sync/changes` or a push `entity`.
struct ShpindexPulledPosition: Sendable, Equatable {
    let bookId: String
    let rev: Int64
    let deleted: Bool
    let locatorData: Data?
    let totalProgression: Double?
    let fileSha256: String?
    let clientTime: Date?
    let updatedAt: Date?
    let deviceName: String?
    /// The pushing device's id (`device_id`), used to tell this device's own echoes apart (task 0219).
    var deviceId: String? = nil
}

extension ShpindexSyncChangeItem {
    func toPositionRecord() -> ShpindexPulledPosition? {
        guard type == "position", !id.isEmpty else { return nil }
        guard !deleted, case .object(let dict) = data,
              case .object = dict["locator"] ?? .null,
              let locator = dict["locator"],
              let raw = try? JSONEncoder().encode(locator),
              raw.count <= ShpindexPositionLocator.maxLocatorBytes else {
            return ShpindexPulledPosition(
                bookId: id, rev: rev, deleted: true, locatorData: nil, totalProgression: nil,
                fileSha256: nil, clientTime: nil, updatedAt: nil, deviceName: nil
            )
        }
        func string(_ key: String) -> String? {
            if case .string(let value) = dict[key] { return value }
            return nil
        }
        let total = ShpindexPositionLocator.summary(of: raw)?.totalProgression
        return ShpindexPulledPosition(
            bookId: id, rev: rev, deleted: false, locatorData: raw,
            totalProgression: total.flatMap { $0.isFinite && (0...1).contains($0) ? $0 : nil },
            fileSha256: string("file_sha256").map { String($0.prefix(128)) },
            clientTime: ShpindexWireDate.parse(string("client_time")),
            updatedAt: ShpindexWireDate.parse(string("updated_at")),
            deviceName: string("device_name").map { String($0.prefix(200)) },
            deviceId: string("device_id").map { String($0.prefix(64)).lowercased() }
        )
    }
}

// MARK: - Wire op (§7.3)

struct ShpindexPositionPushFields: Encodable, Sendable {
    let locator: ShpindexJSONValue
    let fileSha256: String?
    let clientTime: String

    private enum CodingKeys: String, CodingKey {
        case locator
        case fileSha256 = "file_sha256"
        case clientTime = "client_time"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(locator, forKey: .locator)
        if let fileSha256, !fileSha256.isEmpty { try container.encode(fileSha256, forKey: .fileSha256) }
        try container.encode(clientTime, forKey: .clientTime)
    }
}

struct ShpindexPositionPushOp: Encodable, Sendable {
    let opId: String
    let type = "position"
    let action = "set"
    let bookId: String
    let baseRev: Int64
    let fields: ShpindexPositionPushFields

    private enum CodingKeys: String, CodingKey {
        case opId = "op_id", type, action, bookId = "book_id", baseRev = "base_rev", fields
    }

    init?(_ record: ShpindexPositionPushRecord) {
        guard let locator = try? JSONDecoder().decode(ShpindexJSONValue.self, from: record.locatorData),
              case .object = locator else { return nil }
        opId = record.opId.uuidString.lowercased()
        bookId = record.bookId
        baseRev = record.baseRev
        fields = ShpindexPositionPushFields(
            locator: locator, fileSha256: record.fileSha256,
            clientTime: ShpindexWireDate.format(record.clientTime)
        )
    }
}

struct ShpindexPositionPushRequest: Encodable, Sendable {
    let epoch: String?
    let ops: [ShpindexPositionPushOp]

    private enum CodingKeys: String, CodingKey { case epoch, ops }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let epoch, !epoch.isEmpty { try container.encode(epoch, forKey: .epoch) }
        try container.encode(ops, forKey: .ops)
    }
}

// MARK: - New-device restore (task 92 Work 3)

enum ShpindexPositionRestore {
    /// Books whose latest synced position is newer than this are restored.
    static let windowDays = 60
    /// `totalProgression` at or above this counts as finished (the spec has no finished flag).
    static let finishedProgression = 0.98
    /// Upper bound on books queued by one restore.
    static let maxBooks = 20

    struct Candidate: Sendable, Equatable {
        let bookId: String
        let positionTime: Date?
        let totalProgression: Double?
        let positionDeleted: Bool
        let hasFile: Bool
        let bookRemoved: Bool
    }

    /// Book ids to restore, most recently read first.
    static func select(_ candidates: [Candidate], now: Date) -> [String] {
        let cutoff = now.addingTimeInterval(-Double(windowDays) * 86_400)
        return candidates
            .filter { candidate in
                guard !candidate.positionDeleted, candidate.hasFile, !candidate.bookRemoved,
                      let time = candidate.positionTime, time >= cutoff else { return false }
                return (candidate.totalProgression ?? 0) < finishedProgression
            }
            .sorted { ($0.positionTime ?? .distantPast) > ($1.positionTime ?? .distantPast) }
            .prefix(maxBooks)
            .map(\.bookId)
    }
}

// MARK: - Persistence seam

/// Most position ops one claim returns; a full claim means more may be pending.
enum ShpindexPositionClaim {
    static let maxOps = 500
}

/// Position sync storage. Separate from `InkPersisting` so ink test doubles need
/// not implement it; the client reaches it with `store as? any ShpindexPositionPersisting`.
protocol ShpindexPositionPersisting: Sendable {
    /// Pending ops to push; marks each as sent (§16.2: a sent op is never edited).
    func claimPositionOpsForPush() async throws -> [ShpindexPositionPushRecord]
    func applyPositionPushApplied(opId: UUID, bookId: String, rev: Int64) async throws
    func applyPositionPushConflict(opId: UUID, bookId: String, server: ShpindexPulledPosition?) async throws
    /// `gone` or `rejected`: drop the op. `gone` also marks the server row deleted.
    func dropPositionOp(opId: UUID, bookId: String, gone: Bool) async throws
    func pendingPositionOpCount() async throws -> Int
    /// The ops actually put in a request, so retries rotate by real attempts: ops a
    /// byte cap left out of the request keep their place in the queue.
    func markPositionOpsAttempted(opIds: [UUID]) async
    /// Book ids to download on a fresh device, or nil when the local library is not empty.
    func positionRestoreBookIds(now: Date) async throws -> [String]?
}

extension ShpindexPositionPersisting {
    func markPositionOpsAttempted(opIds: [UUID]) async {}
}
