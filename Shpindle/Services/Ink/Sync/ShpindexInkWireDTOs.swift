// Purpose: Exact wire JSON DTOs for shpindex sync protocol v1 (`kind: "ink"`,
// `/v1/sync/changes`, `/v1/sync/push`, `/v1/team/changes`, `410 cursor_expired`)
// matching sync-protocol.md §5, §6, §7.2–§7.4, §8, §9.
//
// Key decisions:
// - `JSONValue` preserves opaque `client_data` and skips unrelated non-ink
//   change rows without decoding failures.
// - ISO-8601 timestamps accept both fractional and whole-second UTC strings.
// - Push ops omit unknown keys and omit immutable fields (`kind`,
//   `client_created_at`, `book_id`/`book`) on update ops (`base_rev > 0`).
//
// @coordinates-with: InkModels.swift, InkRecords.swift, ShpindexInkSyncClient.swift

import Foundation

/// Lossless JSON value used for opaque `client_data` and non-ink change skipping.
enum ShpindexJSONValue: Equatable, Sendable, Codable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([ShpindexJSONValue])
    case object([String: ShpindexJSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int64.self) {
            self = .int(i)
        } else if let d = try? container.decode(Double.self) {
            self = .double(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let a = try? container.decode([ShpindexJSONValue].self) {
            self = .array(a)
        } else if let o = try? container.decode([String: ShpindexJSONValue].self) {
            self = .object(o)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let b): try container.encode(b)
        case .int(let i): try container.encode(i)
        case .double(let d): try container.encode(d)
        case .string(let s): try container.encode(s)
        case .array(let a): try container.encode(a)
        case .object(let o): try container.encode(o)
        }
    }
}

/// ISO-8601 date formatting matching RFC 3339 UTC wire timestamps.
enum ShpindexWireDate {
    static func parse(_ string: String?) -> Date? {
        guard let string, !string.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = fractional.date(from: string) { return d }
        let whole = ISO8601DateFormatter()
        whole.formatOptions = [.withInternetDateTime]
        return whole.date(from: string)
    }

    static func format(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

// MARK: - Error / Problem Detail

struct ShpindexProblemBody: Decodable, Sendable {
    let error: String?
    let code: String?
    let reason: String?
    let message: String?
    let detail: String?

    var errorCode: String? { error ?? code }
}

// MARK: - Push Request (§7.3)

struct ShpindexPushBookRef: Codable, Equatable, Sendable {
    let sha256: String
}

struct ShpindexInkPushFields: Encodable, Equatable, Sendable {
    let kind: String?
    let locator: InkLocator
    let color: String
    let strokes: [InkStroke]
    let opacity: Double
    let width: Double
    let layout: InkLayout
    let fileSha256: String?
    let clientData: ShpindexJSONValue?
    let clientCreatedAt: String?

    private enum CodingKeys: String, CodingKey {
        case kind
        case locator
        case color
        case strokes
        case opacity
        case width
        case layout
        case fileSha256 = "file_sha256"
        case clientData = "client_data"
        case clientCreatedAt = "client_created_at"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let kind { try container.encode(kind, forKey: .kind) }
        try container.encode(locator, forKey: .locator)
        try container.encode(color, forKey: .color)
        try container.encode(strokes, forKey: .strokes)
        try container.encode(opacity, forKey: .opacity)
        try container.encode(width, forKey: .width)
        try container.encode(layout, forKey: .layout)
        if let fileSha256, !fileSha256.isEmpty {
            try container.encode(fileSha256, forKey: .fileSha256)
        }
        if let clientData {
            try container.encode(clientData, forKey: .clientData)
        }
        if let clientCreatedAt {
            try container.encode(clientCreatedAt, forKey: .clientCreatedAt)
        }
    }
}

struct ShpindexPushOp: Encodable, Equatable, Sendable {
    let opId: String
    let type: String
    let action: String
    let id: String
    let baseRev: Int64
    let bookId: String?
    let book: ShpindexPushBookRef?
    let fields: ShpindexInkPushFields?

    private enum CodingKeys: String, CodingKey {
        case opId = "op_id"
        case type
        case action
        case id
        case baseRev = "base_rev"
        case bookId = "book_id"
        case book
        case fields
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(opId, forKey: .opId)
        try container.encode(type, forKey: .type)
        try container.encode(action, forKey: .action)
        try container.encode(id, forKey: .id)
        try container.encode(baseRev, forKey: .baseRev)
        if let bookId, !bookId.isEmpty {
            try container.encode(bookId, forKey: .bookId)
        } else if let book {
            try container.encode(book, forKey: .book)
        }
        if let fields {
            try container.encode(fields, forKey: .fields)
        }
    }

    static func from(outboxOp: InkOutboxOpRecord) -> ShpindexPushOp {
        let opIdStr = outboxOp.opId.uuidString.lowercased()
        let idStr = outboxOp.annotationId.uuidString.lowercased()

        switch outboxOp.action {
        case .delete:
            return ShpindexPushOp(
                opId: opIdStr,
                type: "annotation",
                action: "delete",
                id: idStr,
                baseRev: outboxOp.baseRev,
                bookId: nil,
                book: nil,
                fields: nil
            )
        case .upsert:
            let isCreate = outboxOp.baseRev == 0
            let payload = outboxOp.payload
            let clientDataValue: ShpindexJSONValue? = payload?.clientData.flatMap {
                try? JSONDecoder().decode(ShpindexJSONValue.self, from: $0)
            }
            let fields = payload.map { p in
                ShpindexInkPushFields(
                    kind: isCreate ? "ink" : nil,
                    locator: p.locator,
                    color: p.color,
                    strokes: p.strokes,
                    opacity: p.opacity,
                    width: p.width,
                    layout: p.layout,
                    fileSha256: p.fileSha256,
                    clientData: clientDataValue,
                    clientCreatedAt: isCreate ? ShpindexWireDate.format(p.clientCreatedAt) : nil
                )
            }
            let bookIdTarget: String? = isCreate ? outboxOp.bookId : nil
            let bookRefTarget: ShpindexPushBookRef? = (isCreate && (bookIdTarget == nil || bookIdTarget!.isEmpty))
                ? outboxOp.fileSha256.flatMap { $0.isEmpty ? nil : ShpindexPushBookRef(sha256: $0) }
                : nil
            return ShpindexPushOp(
                opId: opIdStr,
                type: "annotation",
                action: "upsert",
                id: idStr,
                baseRev: outboxOp.baseRev,
                bookId: bookIdTarget,
                book: bookRefTarget,
                fields: fields
            )
        }
    }
}

struct ShpindexPushRequest: Encodable, Sendable {
    let epoch: String?
    let ops: [ShpindexPushOp]

    private enum CodingKeys: String, CodingKey {
        case epoch
        case ops
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let epoch, !epoch.isEmpty {
            try container.encode(epoch, forKey: .epoch)
        }
        try container.encode(ops, forKey: .ops)
    }
}

// MARK: - Push Response (§7.3)

struct ShpindexPushResponse: Decodable, Sendable {
    let results: [ShpindexPushOpResult]
    let headRev: Int64

    private enum CodingKeys: String, CodingKey {
        case results
        case headRev = "head_rev"
    }
}

struct ShpindexPushOpResult: Decodable, Sendable {
    let opId: String?
    let status: String
    let rev: Int64?
    let id: String?
    let bookId: String?
    let replayed: Bool?
    let entity: ShpindexSyncChangeItem?
    let error: ShpindexProblemBody?

    private enum CodingKeys: String, CodingKey {
        case opId = "op_id"
        case status
        case rev
        case id
        case bookId = "book_id"
        case replayed
        case entity
        case error
    }
}

// MARK: - Pull Response (§7.2)

struct ShpindexSyncChangesResponse: Decodable, Sendable {
    let changes: [ShpindexSyncChangeItem]
    let cursor: String
    let epoch: String
    let tenantId: String
    let hasMore: Bool
    let headRev: Int64

    private enum CodingKeys: String, CodingKey {
        case changes
        case cursor
        case epoch
        case tenantId = "tenant_id"
        case hasMore = "has_more"
        case headRev = "head_rev"
    }
}

struct ShpindexSyncChangeItem: Decodable, Sendable {
    let type: String
    let id: String
    let rev: Int64
    let deleted: Bool
    let data: ShpindexJSONValue?

    /// `added_by {user_id, username}`; null, missing or malformed means nobody is named (task 0222).
    private static func addedBy(_ value: ShpindexJSONValue?) -> ShpindexBookAdder? {
        guard case .object(let obj) = value, case .string(let id) = obj["user_id"], !id.isEmpty else { return nil }
        var name: String?
        if case .string(let n) = obj["username"] {
            let trimmed = n.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { name = String(trimmed.prefix(TeamMember.maxUsernameLength)) }
        }
        return ShpindexBookAdder(userId: String(id.prefix(64)), username: name)
    }

    /// Extracts a `ShpindexBookRecord` when `type == "book"`.
    func toBookRecord() -> ShpindexBookRecord? {
        guard type == "book" else { return nil }
        if deleted {
            return ShpindexBookRecord(
                bookId: id,
                fingerprintKey: nil,
                fileSha256: nil,
                rev: rev,
                removed: true,
                purged: true
            )
        }
        guard case .object(let dict) = data else {
            return ShpindexBookRecord(bookId: id, fingerprintKey: nil, fileSha256: nil, rev: rev, removed: false, purged: false)
        }
        var sha: String?
        var fingerprint: String?
        if case .object(let fileObj) = dict["file"] {
            if case .string(let s) = fileObj["sha256"] { sha = s }
            if case .string(let fp) = fileObj["fingerprint"] { fingerprint = fp }
        }
        let removed: Bool
        if case .bool(let r) = dict["removed"] { removed = r } else { removed = false }
        var title: String?
        if case .string(let t) = dict["title"], !t.isEmpty { title = String(t.prefix(300)) }
        return ShpindexBookRecord(
            bookId: id,
            fingerprintKey: fingerprint,
            fileSha256: sha,
            rev: rev,
            removed: removed,
            purged: false,
            title: title,
            addedBy: Self.addedBy(dict["added_by"])
        )
    }

    /// Extracts an `InkAnnotationRecord` when `type == "annotation"`, `!deleted`, and `data.kind == "ink"`.
    func toInkAnnotationRecord() throws -> InkAnnotationRecord? {
        guard type == "annotation", !deleted,
              let data, case .object(let dict) = data,
              case .string(let kind) = dict["kind"], kind == "ink" else {
            return nil
        }
        guard let uuid = UUID(uuidString: id) else {
            throw ShpindexSyncError.decodingError("Invalid annotation UUID: \(id)")
        }
        let rawData = try JSONEncoder().encode(data)
        let wire = try JSONDecoder().decode(ShpindexInkAnnotationData.self, from: rawData)
        return try wire.toRecord(id: uuid, rev: rev)
    }

    /// Extracts a tombstone `(id, bookId, rev)` when `type == "annotation"` and `deleted == true`.
    func toAnnotationTombstone() -> (id: UUID, bookId: String?, rev: Int64)? {
        guard type == "annotation", deleted, let uuid = UUID(uuidString: id) else {
            return nil
        }
        var bookId: String?
        if case .object(let dict) = data, case .string(let b) = dict["book_id"] {
            bookId = b
        }
        return (uuid, bookId, rev)
    }
}

struct ShpindexInkAnnotationData: Decodable, Sendable {
    let bookId: String
    let userId: String?
    let kind: String
    let locator: InkLocator
    let color: String
    let strokes: [InkStroke]
    let opacity: Double?
    let width: Double
    let layout: InkLayout
    let fileSha256: String?
    let clientData: ShpindexJSONValue?
    let clientCreatedAt: String?
    let createdAt: String?
    let updatedAt: String?

    private enum CodingKeys: String, CodingKey {
        case bookId = "book_id"
        case userId = "user_id"
        case kind
        case locator
        case color
        case strokes
        case opacity
        case width
        case layout
        case fileSha256 = "file_sha256"
        case clientData = "client_data"
        case clientCreatedAt = "client_created_at"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    func toRecord(id: UUID, rev: Int64) throws -> InkAnnotationRecord {
        let resolvedOpacity = opacity ?? InkConstants.defaultOpacity
        _ = try InkPayloadValidator.validateStrokes(strokes)
        try InkPayloadValidator.validateParameters(color: color, opacity: resolvedOpacity, width: width)

        let clientDataBytes: Data?
        if let clientData, clientData != .null {
            clientDataBytes = try JSONEncoder().encode(clientData)
        } else {
            clientDataBytes = nil
        }
        let now = Date()
        let created = ShpindexWireDate.parse(createdAt) ?? now
        let clientCreated = ShpindexWireDate.parse(clientCreatedAt) ?? created
        let updated = ShpindexWireDate.parse(updatedAt) ?? created

        return InkAnnotationRecord(
            id: id,
            bookId: bookId,
            bookFingerprintKey: "",
            fileSha256: fileSha256,
            locator: locator,
            color: color,
            opacity: resolvedOpacity,
            width: width,
            strokes: strokes,
            layout: layout,
            clientData: clientDataBytes,
            rev: rev,
            deleted: false,
            clientCreatedAt: clientCreated,
            createdAt: created,
            updatedAt: updated
        )
    }

    func toTeammateRecord(id: UUID, userId fallbackUserId: String, rev: Int64) throws -> TeammateInkAnnotationRecord {
        let resolvedOpacity = opacity ?? InkConstants.defaultOpacity
        _ = try InkPayloadValidator.validateStrokes(strokes)
        try InkPayloadValidator.validateParameters(color: color, opacity: resolvedOpacity, width: width)
        return TeammateInkAnnotationRecord(
            userId: userId ?? fallbackUserId,
            annotationId: id,
            bookId: bookId,
            bookFingerprintKey: nil,
            fileSha256: fileSha256,
            locator: locator,
            color: color,
            opacity: resolvedOpacity,
            width: width,
            strokes: strokes,
            layout: layout,
            rev: rev,
            clientCreatedAt: ShpindexWireDate.parse(clientCreatedAt),
            createdAt: ShpindexWireDate.parse(createdAt),
            updatedAt: ShpindexWireDate.parse(updatedAt)
        )
    }
}

// MARK: - Teammate Feed Response (§7.4)

struct ShpindexTeamChangesResponse: Decodable, Sendable {
    let changes: [ShpindexTeamChangeItem]
    let cursor: String
    let hasMore: Bool
    let headRev: Int64

    private enum CodingKeys: String, CodingKey {
        case changes
        case cursor
        case hasMore = "has_more"
        case headRev = "head_rev"
    }
}

struct ShpindexTeamChangeItem: Decodable, Sendable {
    let type: String
    let id: String
    let userId: String
    let rev: Int64
    let deleted: Bool
    let data: ShpindexJSONValue?

    private enum CodingKeys: String, CodingKey {
        case type
        case id
        case userId = "user_id"
        case rev
        case deleted
        case data
    }

    func toTeamEvent() throws -> TeamInkChangeEvent? {
        switch type {
        case "team_member":
            guard deleted else { return nil }
            return .evictMember(userId: userId)
        case "team_annotation":
            guard let uuid = UUID(uuidString: id) else { return nil }
            if deleted {
                return .deleteAnnotation(userId: userId, annotationId: uuid)
            }
            guard let data, case .object(let dict) = data,
                  case .string(let kind) = dict["kind"], kind == "ink" else {
                return nil
            }
            let rawData = try JSONEncoder().encode(data)
            let wire = try JSONDecoder().decode(ShpindexInkAnnotationData.self, from: rawData)
            let record = try wire.toTeammateRecord(id: uuid, userId: userId, rev: rev)
            return .upsert(record)
        default:
            return nil
        }
    }

    /// Server time of a live teammate annotation row: the later of `created_at` and `updated_at`.
    /// Feeds the high-water mark that decides what is new (task 0236).
    var annotationServerTime: Date? {
        guard type == "team_annotation", !deleted, let data, case .object(let dict) = data else { return nil }
        let times = ["created_at", "updated_at"].compactMap { key -> Date? in
            if case .string(let text) = dict[key] { return ShpindexWireDate.parse(text) }
            return nil
        }
        return times.max()
    }

    /// Task 0236: a NEW teammate highlight or note (not ink or a bookmark, not a delete, not
    /// the signed-in user's own row). New means created after the previous pull's high-water
    /// mark (less `slack`, since `created_at` and `updated_at` come from different server
    /// clocks); an edit of an older row has an old `created_at`. The feed only sends a row's
    /// current state, so a row created and edited between two pulls is still new.
    func toNoteSignal(ownUserId: String?, since mark: Date, slack: TimeInterval = 5) -> TeamNoteSignal? {
        guard type == "team_annotation", !deleted,
              let data, case .object(let dict) = data,
              case .string(let kindName) = dict["kind"], let kind = TeamNoteSignal.Kind(rawValue: kindName),
              case .string(let bookId) = dict["book_id"], !bookId.isEmpty, bookId.utf8.count <= 128,
              case .string(let createdText) = dict["created_at"], let created = ShpindexWireDate.parse(createdText),
              created > mark.addingTimeInterval(-slack) else { return nil }
        let author = userId.lowercased()
        if let ownUserId, author == ownUserId.lowercased() { return nil }
        return TeamNoteSignal(userId: author, bookId: bookId, kind: kind, row: wireRow(dict, author: author), annotationId: id)
    }

    /// The row in `team/annotations` wire shape, so the update list can parse it with
    /// `ShpindexTeamWire.annotations`. Nil when it would be oversized.
    private func wireRow(_ dict: [String: ShpindexJSONValue], author: String) -> Data? {
        var row = dict
        row["id"] = .string(id)
        row["user_id"] = .string(author)
        guard let data = try? JSONEncoder().encode(ShpindexJSONValue.object(row)),
              data.count <= 32 * 1024 else { return nil }
        return data
    }
}
