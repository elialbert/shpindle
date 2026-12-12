// Purpose: In-memory Shpindex server for annotation sync tests (task 0095). It
// implements the parts of booksync §7.2, §7.3, §8 and §9 the client relies on for
// highlights, notes and bookmarks: one server-wide rev counter, field-level
// conflicts with `field_meta`, note merging, delete-wins tombstones, `gone` for
// updates to tombstones, and `retry` for an unknown book. Each device talks to it
// through its own `DeviceTransport`, so a two-device round trip runs in one test.

import Foundation
@testable import Shpindle

actor ShpindexAnnotationFakeServer {
    struct Row {
        var kind: String
        var bookId: String
        var rev: Int64
        var deleted: Bool
        var fields: [String: Any]
        var fieldMeta: [String: (rev: Int64, device: String)]
    }

    private(set) var headRev: Int64 = 1
    private(set) var rows: [String: Row] = [:]
    private(set) var pushedOps: [[String: Any]] = []
    private var books: [String: String] = [:] // book id -> sha256
    private var bookFingerprints: [String: String] = [:]
    /// Overrides the status of the next op (e.g. "rejected").
    private var forcedStatuses: [String] = []

    func addBook(id: String, sha: String, fingerprint: String) {
        books[id] = sha
        bookFingerprints[id] = fingerprint
    }

    func forceNextStatus(_ status: String) { forcedStatuses.append(status) }

    /// Simulates another device editing a field (bumps field_meta).
    func serverEdit(id: String, field: String, value: String, device: String = "web") {
        guard var row = rows[id], !row.deleted else { return }
        headRev += 1
        row.fields[field] = value
        row.fieldMeta[field] = (headRev, device)
        row.rev = headRev
        rows[id] = row
    }

    func serverDelete(id: String) {
        guard var row = rows[id], !row.deleted else { return }
        headRev += 1
        row.deleted = true
        row.fields = [:]
        row.rev = headRev
        rows[id] = row
    }

    struct RowSummary: Sendable, Equatable {
        let kind: String
        let deleted: Bool
        let rev: Int64
        let color: String?
        let note: String?
        let title: String?
        let highlightText: String?
    }

    func row(_ id: UUID) -> RowSummary? {
        guard let row = rows[id.uuidString.lowercased()] else { return nil }
        let text = (row.fields["locator"] as? [String: Any])?["text"] as? [String: Any]
        return RowSummary(
            kind: row.kind, deleted: row.deleted, rev: row.rev, color: row.fields["color"] as? String,
            note: row.fields["note"] as? String, title: row.fields["title"] as? String,
            highlightText: text?["highlight"] as? String
        )
    }

    var liveRowCount: Int { rows.values.filter { !$0.deleted }.count }

    /// Pushed annotation ops as JSON (an array of op objects).
    func opsJSON(ofType type: String = "annotation") throws -> [UInt8] {
        Array(try JSONSerialization.data(withJSONObject: pushedOps.filter { $0["type"] as? String == type }))
    }

    func clearPushedOps() { pushedOps = [] }

    // MARK: - HTTP

    func handle(_ request: ShpindexHTTPRequest, device: String) throws -> ShpindexHTTPResponse {
        switch request.url.path {
        case "/v1/sync/changes":
            let cursor = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "cursor" }?.value
            return try json(pull(cursor: cursor))
        case "/v1/team/changes":
            return try json(["changes": [], "cursor": "ti:1", "has_more": false, "head_rev": headRev])
        case "/v1/sync/push":
            let body = (try JSONSerialization.jsonObject(with: request.body ?? Data())) as? [String: Any] ?? [:]
            let ops = body["ops"] as? [[String: Any]] ?? []
            pushedOps.append(contentsOf: ops)
            let results = ops.map { apply($0, device: device) }
            return try json(["results": results, "head_rev": headRev])
        default:
            return ShpindexHTTPResponse(statusCode: 404, body: Data())
        }
    }

    private func json(_ object: [String: Any]) throws -> ShpindexHTTPResponse {
        ShpindexHTTPResponse(statusCode: 200, body: try JSONSerialization.data(withJSONObject: object))
    }

    private func pull(cursor: String?) -> [String: Any] {
        let since = cursor.flatMap { Int64($0.split(separator: ":").last ?? "") } ?? 0
        var changes: [[String: Any]] = []
        if since < 1 {
            for (id, sha) in books.sorted(by: { $0.key < $1.key }) {
                changes.append([
                    "type": "book", "id": id, "rev": 1, "deleted": false,
                    "data": ["removed": false, "file": ["sha256": sha, "fingerprint": bookFingerprints[id] ?? ""]],
                ])
            }
        }
        for (id, row) in rows.sorted(by: { $0.value.rev < $1.value.rev }) where row.rev > since {
            changes.append(entity(id: id, row: row))
        }
        return [
            "changes": changes, "cursor": "i:ep1:tenantA:\(headRev)", "epoch": "ep1",
            "tenant_id": "tenantA", "has_more": false, "head_rev": headRev,
        ]
    }

    private func entity(id: String, row: Row) -> [String: Any] {
        if row.deleted {
            return ["type": "annotation", "id": id, "rev": row.rev, "deleted": true, "data": ["book_id": row.bookId]]
        }
        var data = row.fields
        data["book_id"] = row.bookId
        data["kind"] = row.kind
        return ["type": "annotation", "id": id, "rev": row.rev, "deleted": false, "data": data]
    }

    private func apply(_ op: [String: Any], device: String) -> [String: Any] {
        let opId = op["op_id"] as? String ?? ""
        if !forcedStatuses.isEmpty {
            return ["op_id": opId, "status": forcedStatuses.removeFirst(), "error": ["error": "validation_failed"]]
        }
        guard op["type"] as? String == "annotation" else {
            headRev += 1
            return ["op_id": opId, "status": "applied", "rev": headRev]
        }
        let id = (op["id"] as? String ?? "").lowercased()
        let baseRev = (op["base_rev"] as? NSNumber)?.int64Value ?? 0
        let fields = op["fields"] as? [String: Any] ?? [:]

        if op["action"] as? String == "delete" {
            guard var row = rows[id], !row.deleted else { return ["op_id": opId, "status": "applied", "rev": headRev] }
            headRev += 1
            row.deleted = true
            row.fields = [:]
            row.rev = headRev
            rows[id] = row
            return ["op_id": opId, "status": "applied", "rev": headRev]
        }

        guard var row = rows[id] else {
            guard baseRev == 0 else { return ["op_id": opId, "status": "gone"] }
            let bookId: String? = (op["book_id"] as? String).flatMap { books[$0] != nil ? $0 : nil }
                ?? ((op["book"] as? [String: Any])?["sha256"] as? String).flatMap { sha in
                    books.first { $0.value == sha }?.key
                }
            guard let bookId else {
                return ["op_id": opId, "status": "retry", "error": ["error": "book_not_found"]]
            }
            guard let kind = fields["kind"] as? String, fields["locator"] is [String: Any] else {
                return ["op_id": opId, "status": "rejected", "error": ["error": "validation_failed"]]
            }
            headRev += 1
            var stored = fields
            stored.removeValue(forKey: "kind")
            rows[id] = Row(
                kind: kind, bookId: bookId, rev: headRev, deleted: false, fields: stored,
                fieldMeta: stored.mapValues { _ in (headRev, device) }
            )
            return ["op_id": opId, "status": "applied", "rev": headRev, "id": id, "book_id": bookId]
        }
        if row.deleted { return ["op_id": opId, "status": "gone"] }

        var conflicts: [[String: Any]] = []
        var merged = false
        var changed: [String: Any] = [:]
        for (field, value) in fields where !["kind", "client_created_at"].contains(field) {
            let meta = row.fieldMeta[field]
            let concurrent = (meta?.rev ?? 0) > baseRev && meta?.device != device
            let current = row.fields[field]
            if concurrent && !Self.same(current, value) {
                if field == "note", let server = current as? String, let incoming = value as? String {
                    if server.isEmpty || incoming.contains(server) { changed[field] = incoming }
                    else if !incoming.isEmpty && !server.contains(incoming) { changed[field] = server + "\n\n" + incoming }
                    merged = true
                } else {
                    conflicts.append(["field": field, "server": current ?? NSNull(), "yours": value])
                }
            } else if !Self.same(current, value) {
                changed[field] = value
            }
        }
        if !changed.isEmpty {
            headRev += 1
            for (field, value) in changed {
                row.fields[field] = value
                row.fieldMeta[field] = (headRev, device)
            }
            row.rev = headRev
            rows[id] = row
        }
        let status = !conflicts.isEmpty ? "conflict" : (merged ? "merged" : "applied")
        var result: [String: Any] = ["op_id": opId, "status": status, "rev": row.rev]
        if status != "applied" {
            result["entity"] = entity(id: id, row: row)
            result["conflicts"] = conflicts
        }
        return result
    }

    private static func same(_ lhs: Any?, _ rhs: Any?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case (nil, is NSNull), (is NSNull, nil): return true
        case let (l as NSObject, r as NSObject): return l.isEqual(r)
        default: return false
        }
    }
}

/// One device's view of the fake server.
struct ShpindexAnnotationDeviceTransport: ShpindexHTTPTransport {
    let server: ShpindexAnnotationFakeServer
    let device: String

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        try await server.handle(request, device: device)
    }
}
