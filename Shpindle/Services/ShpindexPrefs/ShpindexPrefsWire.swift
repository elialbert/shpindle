// Purpose: Task 0111 — wire DTOs for §23: `GET /v1/prefs`, `PATCH /v1/prefs`
// (request, 200 and 409 bodies) and the `pref` rows of `/v1/sync/changes`.
//
// @coordinates-with: ShpindexPrefsState.swift, ShpindexPrefsSync.swift,
//   ShpindexInkWireDTOs.swift (ShpindexJSONValue, ShpindexSyncChangeItem)

import Foundation

/// One preference entry or tombstone as the server sends it.
struct ShpindexPulledPref: Equatable, Sendable, Decodable {
    let key: String
    let scope: String
    let rev: Int64
    let deleted: Bool
    let value: ShpindexJSONValue?

    var id: ShpindexPrefEntryID { ShpindexPrefEntryID(scope: scope, key: key) }

    init(key: String, scope: String, rev: Int64, deleted: Bool, value: ShpindexJSONValue?) {
        self.key = key
        self.scope = scope
        self.rev = rev
        self.deleted = deleted
        self.value = value
    }

    private enum CodingKeys: String, CodingKey { case key, scope, rev, deleted, value }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = try container.decode(String.self, forKey: .key)
        scope = try container.decode(String.self, forKey: .scope)
        rev = try container.decode(Int64.self, forKey: .rev)
        deleted = try container.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
        value = try container.decodeIfPresent(ShpindexJSONValue.self, forKey: .value)
    }
}

extension ShpindexSyncChangeItem {
    /// A `pref` row of the own feed (§23.7); nil for other types or a malformed row.
    func toPulledPref() -> ShpindexPulledPref? {
        guard type == "pref", case .object(let fields)? = data,
              case .string(let key)? = fields["key"], case .string(let scope)? = fields["scope"] else { return nil }
        return ShpindexPulledPref(key: key, scope: scope, rev: rev, deleted: deleted,
                                  value: deleted ? nil : fields["value"])
    }
}

/// Lenient decode of a list: rows that fail to decode are skipped, not fatal.
/// Every element is consumed through `LossyRow`, whose init never throws, so the
/// container always advances (review #119: a row like `1e400` that no type can
/// decode used to stall the loop). At most `maxItems` rows are kept.
struct ShpindexLossyPrefList: Decodable, Sendable {
    static let maxItems = 2_048

    let items: [ShpindexPulledPref]

    private struct LossyRow: Decodable {
        let row: ShpindexPulledPref?
        init(from decoder: Decoder) { row = try? ShpindexPulledPref(from: decoder) }
    }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var items: [ShpindexPulledPref] = []
        while !container.isAtEnd, items.count < Self.maxItems {
            let before = container.currentIndex
            let element = try container.decode(LossyRow.self)
            guard container.currentIndex > before else { break }
            if let row = element.row { items.append(row) }
        }
        self.items = items
    }
}

struct ShpindexPrefsGetResponse: Decodable, Sendable {
    let prefs: ShpindexLossyPrefList
    let epoch: String?
    let headRev: Int64?

    private enum CodingKeys: String, CodingKey {
        case prefs, epoch
        case headRev = "head_rev"
    }
}

struct ShpindexPrefsPatchRequest: Encodable, Sendable {
    struct Change: Encodable, Sendable {
        let key: String
        let scope: String
        /// Always encoded; `.null` deletes the entry (§23.5).
        let value: ShpindexJSONValue
        let baseRev: Int64

        private enum CodingKeys: String, CodingKey {
            case key, scope, value
            case baseRev = "base_rev"
        }
    }

    let epoch: String?
    let changes: [Change]

    init(epoch: String?, changes: [ShpindexPrefPendingChange]) {
        self.epoch = epoch
        self.changes = changes.map {
            Change(key: $0.id.key, scope: $0.id.scope, value: $0.value ?? .null, baseRev: $0.baseRev)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(epoch, forKey: .epoch)
        try container.encode(changes, forKey: .changes)
    }

    private enum CodingKeys: String, CodingKey { case epoch, changes }
}

struct ShpindexPrefsPatchResponse: Decodable, Sendable {
    let prefs: [ShpindexPulledPref]
}

/// Problem body of a `409`, `410` or `422` from the prefs routes (§15, §23.5).
struct ShpindexPrefsProblem: Decodable, Sendable {
    struct FieldError: Decodable, Sendable {
        let path: String?
        let code: String?
    }

    struct Entity: Decodable, Sendable {
        let prefs: ShpindexLossyPrefList?
    }

    let code: String?
    let error: String?
    let reason: String?
    let errors: [FieldError]?
    let entity: Entity?

    var errorCode: String? { code ?? error }

    /// Indices named by `errors[].path` as `changes[<i>]`.
    var changeIndices: [Int] {
        (errors ?? []).compactMap { item in
            guard let path = item.path, path.hasPrefix("changes["),
                  let close = path.firstIndex(of: "]") else { return nil }
            return Int(path[path.index(path.startIndex, offsetBy: 8)..<close])
        }
    }
}
