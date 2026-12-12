// Purpose: In-memory Shpindex preference server for task 0111 tests. Implements
// the parts of spec §23 the client relies on: per-entry revs from one counter,
// the stale rule (rev > base_rev, other device, different value), all-or-nothing
// PATCH with 409 `entity.prefs`, never-synced 422, epoch 410, and `GET /v1/prefs`.

import Foundation
@testable import Shpindle

actor ShpindexPrefsFakeServer {
    struct Entry: Equatable {
        var rev: Int64
        var value: ShpindexJSONValue?
        var device: String
    }

    private(set) var headRev: Int64 = 100
    private(set) var entries: [ShpindexPrefEntryID: Entry] = [:]
    private(set) var patchBodies: [[String: Any]] = []
    var epoch = "e1"
    var advertisesPrefs = true
    /// Status codes to answer the next PATCH with instead of handling it.
    private var forcedPatchStatuses: [Int] = []

    func forceNextPatch(_ status: Int) { forcedPatchStatuses.append(status) }
    func setAdvertisesPrefs(_ flag: Bool) { advertisesPrefs = flag }
    func setEpoch(_ value: String) { epoch = value }

    /// Another device writes directly.
    func serverSet(_ key: String, scope: String = "global", _ value: ShpindexJSONValue?, device: String = "other") {
        headRev += 1
        entries[ShpindexPrefEntryID(scope: scope, key: key)] = Entry(rev: headRev, value: value, device: device)
    }

    func value(_ key: String, scope: String = "global") -> ShpindexJSONValue? {
        entries[ShpindexPrefEntryID(scope: scope, key: key)]?.value
    }

    func rev(_ key: String, scope: String = "global") -> Int64? {
        entries[ShpindexPrefEntryID(scope: scope, key: key)]?.rev
    }

    var patchCount: Int { patchBodies.count }

    func patchBodyData(last: Bool) -> Data? {
        guard let body = last ? patchBodies.last : patchBodies.first else { return nil }
        return try? JSONSerialization.data(withJSONObject: body)
    }

    /// Every key ever sent in a PATCH.
    var sentKeys: [String] {
        patchBodies.flatMap { ($0["changes"] as? [[String: Any]] ?? []).compactMap { $0["key"] as? String } }
    }

    /// Feed rows (`/v1/sync/changes` shape) for everything after `since`.
    func feedRows(since: Int64) -> [ShpindexPulledPref] {
        entries.filter { $0.value.rev > since }.sorted { $0.value.rev < $1.value.rev }.map {
            ShpindexPulledPref(key: $0.key.key, scope: $0.key.scope, rev: $0.value.rev,
                               deleted: $0.value.value == nil, value: $0.value.value)
        }
    }

    func handle(_ request: ShpindexHTTPRequest, device: String) throws -> ShpindexHTTPResponse {
        switch (request.method, request.url.path) {
        case ("GET", "/v1/server"):
            return try json(200, ["name": "fake", "features": advertisesPrefs ? ["prefs"] : []])
        case ("GET", "/v1/prefs"):
            let live = entries.filter { $0.value.value != nil }.sorted { $0.value.rev < $1.value.rev }
            return try json(200, ["prefs": live.map { entryJSON($0.key, $0.value) }, "epoch": epoch, "head_rev": headRev])
        case ("PATCH", "/v1/prefs"):
            return try patch(request.body ?? Data(), device: device)
        default:
            return ShpindexHTTPResponse(statusCode: 404)
        }
    }

    private func patch(_ body: Data, device: String) throws -> ShpindexHTTPResponse {
        let object = try JSONSerialization.jsonObject(with: body) as? [String: Any] ?? [:]
        patchBodies.append(object)
        if !forcedPatchStatuses.isEmpty {
            let status = forcedPatchStatuses.removeFirst()
            return try json(status, ["code": status == 410 ? "cursor_expired" : "forced", "reason": "epoch_changed"])
        }
        if let sentEpoch = object["epoch"] as? String, sentEpoch != epoch {
            return try json(410, ["code": "cursor_expired", "reason": "epoch_changed"])
        }
        let changes = object["changes"] as? [[String: Any]] ?? []
        var stale: [(Int, ShpindexPrefEntryID)] = []
        var never: [Int] = []
        for (index, change) in changes.enumerated() {
            let key = change["key"] as? String ?? ""
            if ShpindexPrefCatalog.isNeverSynced(key) { never.append(index) }
            let id = ShpindexPrefEntryID(scope: change["scope"] as? String ?? "", key: key)
            let base = (change["base_rev"] as? NSNumber)?.int64Value
            let value = try decodeValue(change["value"])
            if let base, let current = entries[id], current.rev > base, current.device != device, current.value != value {
                stale.append((index, id))
            }
        }
        if !never.isEmpty {
            return try json(422, ["code": "validation_failed",
                                  "errors": never.map { ["path": "changes[\($0)]", "code": "never_synced"] }])
        }
        if !stale.isEmpty {
            return try json(409, [
                "code": "precondition_failed",
                "errors": stale.map { ["path": "changes[\($0.0)]", "code": "conflict"] },
                "entity": ["prefs": stale.map { entryJSON($0.1, entries[$0.1]!) }],
            ])
        }
        var results: [[String: Any]] = []
        for change in changes {
            let id = ShpindexPrefEntryID(scope: change["scope"] as? String ?? "", key: change["key"] as? String ?? "")
            let value = try decodeValue(change["value"])
            if let current = entries[id], current.value == value {
                results.append(entryJSON(id, current))
                continue
            }
            if value == nil, entries[id] == nil {
                results.append(["key": id.key, "scope": id.scope, "rev": 0, "deleted": true])
                continue
            }
            headRev += 1
            entries[id] = Entry(rev: headRev, value: value, device: device)
            results.append(entryJSON(id, entries[id]!))
        }
        return try json(200, ["prefs": results])
    }

    private func decodeValue(_ raw: Any?) throws -> ShpindexJSONValue? {
        guard let raw, !(raw is NSNull) else { return nil }
        let data = try JSONSerialization.data(withJSONObject: [raw])
        return try JSONDecoder().decode([ShpindexJSONValue].self, from: data).first
    }

    private func entryJSON(_ id: ShpindexPrefEntryID, _ entry: Entry) -> [String: Any] {
        var object: [String: Any] = ["key": id.key, "scope": id.scope, "rev": entry.rev, "deleted": entry.value == nil]
        if let value = entry.value, let data = try? JSONEncoder().encode([value]),
           let array = try? JSONSerialization.jsonObject(with: data) as? [Any], let first = array.first {
            object["value"] = first
            object["updated_at"] = "2026-12-10T09:00:00Z"
        }
        return object
    }

    private func json(_ status: Int, _ object: [String: Any]) throws -> ShpindexHTTPResponse {
        ShpindexHTTPResponse(statusCode: status, body: try JSONSerialization.data(withJSONObject: object))
    }
}

/// One device's connection to the fake server.
struct ShpindexPrefsFakeTransport: ShpindexHTTPTransport {
    let server: ShpindexPrefsFakeServer
    let device: String

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        try await server.handle(request, device: device)
    }
}
