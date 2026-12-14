// Purpose: Task 0111 — the local preference store of §23.8: every synced entry
// with its server `rev`, the pending mark and `base_rev` of local edits, and the
// keys pulled from the server that wait to be applied. Pure value type: the
// engine (ShpindexPrefsSync) persists it and does the I/O.
//
// Key decisions:
// - Entries are keyed on (scope, key), as the feed requires (§23.7).
// - A pulled tombstone is kept as an entry with no value, so the lookup resets
//   the setting to its default. A key with no entry in any of its scopes is
//   left alone locally (never reset because the server simply has nothing).
// - Pulled values are *staged*: they change the entry at once but reach
//   UserDefaults only through `applyStaged`, which the engine runs at the next
//   book open or app foreground (§23.8 rule 2).
// - A local edit made after a PATCH was sent is newer than the server's answer:
//   it stays pending with the returned rev as its base (§23.8 rules 4–5).
//
// @coordinates-with: ShpindexPrefCatalog.swift, ShpindexPrefsSync.swift, ShpindexPrefsWire.swift

import Foundation

struct ShpindexPrefEntryID: Hashable, Codable, Sendable {
    let scope: String
    let key: String
}

struct ShpindexPrefEntry: Codable, Equatable, Sendable {
    /// Server rev last seen for this entry, 0 when the server never had it.
    var rev: Int64 = 0
    /// Stored value; nil after a delete (tombstone).
    var value: ShpindexJSONValue?
    var pending = false
    /// For a pending entry: the rev it had when first edited (§23.8 rule 3).
    var baseRev: Int64 = 0
    /// Bumped on every local edit, so a PATCH answer can tell a newer edit.
    var editCount = 0
    /// For a pending entry: whether it held a value at `baseRev` (false: never seen,
    /// or a tombstone). nil on state saved before task 0214: then `baseRev != 0`.
    var baseHadValue: Bool?

    /// The pending edit was made on top of "no value here".
    var isBasedOnNoValue: Bool { !(baseHadValue ?? (baseRev != 0)) }
}

/// One pending change as sent in a PATCH.
struct ShpindexPrefPendingChange: Equatable, Sendable {
    let id: ShpindexPrefEntryID
    let value: ShpindexJSONValue?
    let baseRev: Int64
    let editCount: Int
}

/// How a known preference resolves from the stored entries (§23.3).
enum ShpindexPrefResolution: Equatable, Sendable {
    case value(ShpindexJSONValue)
    /// Entries exist but none is usable (deleted or unexpected): built-in default.
    case defaultValue
    /// The server has nothing for this key: leave the local value alone.
    case unset
}

struct ShpindexPrefsState: Codable, Equatable, Sendable {
    /// Bound on stored entries; server JSON is untrusted (§23.6 allows 512 live).
    /// What may be remembered after pruning: the catalog's keys, in the scopes this
    /// device edits or reads. Unknown keys and other devices' scopes never use the cap.
    struct Retention: Sendable {
        var keys: Set<String> = []
        var scopes: Set<String> = []
        static let none = Retention()
        func allows(_ id: ShpindexPrefEntryID) -> Bool { keys.contains(id.key) && scopes.contains(id.scope) }
    }

    static let maxEntries = 1_024
    /// Bound on remembered pruned revs: the catalog has a few dozen keys, two scopes each.
    static let maxPrunedRevs = 256
    static let maxValueBytes = 4_096
    static let maxNesting = 16
    static let maxChangesPerPatch = 512

    var entries: [ShpindexPrefEntryID: ShpindexPrefEntry] = [:]
    /// Bumped on every save; the newer of UserDefaults and the durable file wins on
    /// load (task 0137). nil on state saved before this existed.
    var saveGeneration: Int64?
    var epoch: String?
    /// §23.8 rule 8 has run for this account on this device.
    var initialLoadDone = false
    /// Keys pulled or adopted from the server that are not yet applied locally.
    var staged: Set<String> = []
    /// Catalog keys already offered to the server at first use or by a later seed.
    /// nil on state saved before this existed. Keys registered in a later app
    /// version are absent here and get seeded once (task 0119).
    var seededKeys: Set<String>?
    /// Last known server rev of catalog entries whose settled tombstone was pruned
    /// (task 0137). The next local edit of such a key sends this as `base_rev`
    /// instead of 0, which the server would answer with 409 against the tombstone.
    /// Bounded by the catalog size; nil on state saved before this existed.
    var prunedRevs: [ShpindexPrefEntryID: Int64]?
    /// Task 0214 (review of #219): the `head_rev` of the last read that listed every
    /// live entry (`GET /v1/prefs`; for a feed resync, its newest rev). A tombstone
    /// at or below it already existed then and was left out as history; one above
    /// it is a reset made since, which the feed brings (§23.7). nil on older state
    /// (and before the first read): every tombstone conflict is then a reset.
    var listedThroughRev: Int64?
    /// What the engine last saw in UserDefaults for each catalog key, saved with the
    /// state. A staged remote value waits to be applied, so the stored state alone
    /// cannot tell an untouched local value from an unrecorded edit made while it
    /// waited; comparing with this can (task 0147). nil on older state.
    var localBaseline: [String: ShpindexJSONValue]?

    // MARK: - Local edits (§23.8 rule 3)

    mutating func recordLocal(_ id: ShpindexPrefEntryID, value: ShpindexJSONValue?) {
        guard !ShpindexPrefCatalog.isNeverSynced(id.key) else { return }
        var entry = entries[id] ?? ShpindexPrefEntry(rev: prunedRevs?[id] ?? 0)
        prunedRevs?[id] = nil
        if !entry.pending {
            entry.pending = true
            entry.baseRev = entry.rev
            entry.baseHadValue = entry.value != nil
        }
        entry.value = value
        entry.editCount += 1
        entries[id] = entry
        // The user's own value wins over anything still waiting to apply.
        staged.remove(id.key)
    }

    /// Pending entries to send, never-synced keys excluded (they are never sent).
    func pendingChanges(limit: Int = maxChangesPerPatch) -> [ShpindexPrefPendingChange] {
        entries
            .filter { $0.value.pending && !ShpindexPrefCatalog.isNeverSynced($0.key.key) }
            .sorted { ($0.key.key, $0.key.scope) < ($1.key.key, $1.key.scope) }
            .prefix(limit)
            .map { ShpindexPrefPendingChange(id: $0.key, value: $0.value.value, baseRev: $0.value.baseRev,
                                             editCount: $0.value.editCount) }
    }

    // MARK: - Pulled rows (§23.8 rule 6)

    /// Applies one row from the feed. Returns true when the stored entry changed.
    @discardableResult
    mutating func applyPulled(_ row: ShpindexPulledPref) -> Bool {
        guard Self.isAcceptable(row) else { return false }
        let id = row.id
        if let entry = entries[id] {
            guard row.rev > entry.rev, !entry.pending else { return false }
        } else if entries.count >= Self.maxEntries || row.rev <= (prunedRevs?[id] ?? 0) {
            return false
        }
        var entry = entries[id] ?? ShpindexPrefEntry()
        prunedRevs?[id] = nil
        entry.rev = row.rev
        entry.value = row.deleted ? nil : row.value
        entries[id] = entry
        staged.insert(id.key)
        return true
    }

    /// A read without `since` (§23.5) or a pruned/tenant resync (§23.7): the rows
    /// replace every synced entry; pending local edits stay.
    mutating func replaceAll(
        with rows: [ShpindexPulledPref], epoch: String?, headRev: Int64? = nil, retaining retention: Retention = .none
    ) {
        let incoming = Dictionary(rows.filter(Self.isAcceptable).map { ($0.id, $0) }, uniquingKeysWith: { $0.rev >= $1.rev ? $0 : $1 })
        let through = headRev ?? incoming.values.map(\.rev).max() ?? 0
        let sameEpoch = epoch == nil || epoch == self.epoch
        listedThroughRev = sameEpoch ? max(listedThroughRev ?? 0, through) : through
        // A synced entry the server no longer has becomes a local tombstone, so the
        // next apply falls back (other scope, then default) instead of leaving the
        // old value in place (review #119 finding 4).
        for (id, entry) in entries where !entry.pending && incoming[id] == nil {
            if entry.value != nil {
                entries[id] = ShpindexPrefEntry(rev: entry.rev, value: nil, editCount: entry.editCount)
                staged.insert(id.key)
            } else if !staged.contains(id.key) {
                // An old tombstone, already applied: drop it so they never pile up.
                forget(id, rev: entry.rev, retaining: retention)
            }
        }
        for (id, row) in incoming {
            if var entry = entries[id], entry.pending {
                entry.rev = max(entry.rev, row.rev)
                entries[id] = entry
                continue
            }
            guard entries[id] != nil || entries.count < Self.maxEntries else { continue }
            prunedRevs?[id] = nil
            entries[id] = ShpindexPrefEntry(rev: row.rev, value: row.deleted ? nil : row.value)
            staged.insert(id.key)
        }
        if let epoch { self.epoch = epoch }
    }

    /// §23.7 after `epoch_changed`/`tenant_and_epoch_changed`: a restored server may
    /// have lost entries. Keep them, resend them and every pending edit with base 0.
    mutating func rebaseAfterEpochChange(with rows: [ShpindexPulledPref], epoch: String?, headRev: Int64? = nil) {
        let incoming = Dictionary(rows.filter(Self.isAcceptable).map { ($0.id, $0) }, uniquingKeysWith: { $0.rev >= $1.rev ? $0 : $1 })
        prunedRevs = nil  // revs of the old epoch mean nothing on the restored server
        listedThroughRev = headRev ?? incoming.values.map(\.rev).max() ?? 0
        for (id, var entry) in entries {
            if entry.pending {
                entry.baseRev = 0
                entry.baseHadValue = false
                entry.rev = incoming[id]?.rev ?? 0
            } else if let row = incoming[id] {
                entry.rev = row.rev
                if entry.value != (row.deleted ? nil : row.value) {
                    entry.value = row.deleted ? nil : row.value
                    staged.insert(id.key)
                }
            } else if entry.value != nil {
                entry = ShpindexPrefEntry(rev: 0, value: entry.value, pending: true, baseRev: 0, editCount: entry.editCount + 1)
            } else {
                entries[id] = nil
                continue
            }
            entries[id] = entry
        }
        for (id, row) in incoming where entries[id] == nil && entries.count < Self.maxEntries {
            entries[id] = ShpindexPrefEntry(rev: row.rev, value: row.deleted ? nil : row.value)
            staged.insert(id.key)
        }
        if let epoch { self.epoch = epoch }
    }

    /// Drops settled (non-pending) tombstones of these keys once they are applied.
    mutating func pruneTombstones(for keys: Set<String>, retaining retention: Retention = .none) {
        for (id, entry) in entries where keys.contains(id.key) && !entry.pending && entry.value == nil {
            forget(id, rev: entry.rev, retaining: retention)
        }
    }

    /// Removes a settled entry but remembers its rev for the next local edit.
    private mutating func forget(_ id: ShpindexPrefEntryID, rev: Int64, retaining retention: Retention) {
        entries[id] = nil
        guard rev > 0, retention.allows(id) else { return }
        var revs = prunedRevs ?? [:]
        if revs.count < Self.maxPrunedRevs { revs[id] = max(rev, revs[id] ?? 0) }
        prunedRevs = revs
    }

    // MARK: - PATCH answers (§23.8 rules 4, 5, 7)

    /// `200`: store each returned rev; clear the pending mark unless the entry was
    /// edited again after the request was sent.
    mutating func applyPatchSuccess(sent: [ShpindexPrefPendingChange], results: [ShpindexPulledPref]) {
        for (change, result) in zip(sent, results) where result.id == change.id {
            guard var entry = entries[change.id] else { continue }
            entry.rev = result.rev
            if entry.editCount == change.editCount {
                entry.pending = false
                entry.baseRev = 0
                entry.baseHadValue = nil
            } else {
                entry.baseRev = result.rev
                entry.baseHadValue = !result.deleted
            }
            entries[change.id] = entry
        }
    }

    /// `409`: the server's entries win and are staged, except where the user edited
    /// again after the request was sent — that edit is newer and is resent on top
    /// of the server's rev.
    ///
    /// Task 0214: also except a tombstone that is history, answering an edit made on
    /// top of no value. `GET /v1/prefs` lists no tombstones (§23.5), so a key another
    /// device once reset is sent with base 0 and comes back as this conflict. Both
    /// sides say "no value": adopting it would only drop the user's edit and reset
    /// the setting, so the edit is resent on top of the tombstone's rev instead.
    /// History means at or below `listedThroughRev`: a reset made after that read
    /// (another device set and reset the key while this one was offline) is news,
    /// and wins as rule 5 says (review of #219). State saved before the cursor was
    /// kept cannot tell the two apart: the tombstone wins (review round 2), until the
    /// next full read sets the cursor.
    mutating func adoptConflicts(_ rows: [ShpindexPulledPref], sent: [ShpindexPrefPendingChange]) {
        let sentCounts = Dictionary(sent.map { ($0.id, $0.editCount) }, uniquingKeysWith: { first, _ in first })
        for row in rows where Self.isAcceptable(row) {
            var entry = entries[row.id] ?? ShpindexPrefEntry()
            let editedSince = entry.pending && sentCounts[row.id].map { entry.editCount != $0 } == true
            if editedSince || (entry.pending && row.deleted && entry.isBasedOnNoValue && isHistory(row)) {
                entry.rev = row.rev
                entry.baseRev = row.rev
                entry.baseHadValue = !row.deleted
            } else {
                entry = ShpindexPrefEntry(rev: row.rev, value: row.deleted ? nil : row.value,
                                          editCount: entry.editCount)
                staged.insert(row.id.key)
            }
            entries[row.id] = entry
        }
    }

    /// A tombstone the last full read left out, rather than a reset made since.
    /// Unknown without the cursor, and then treated as a reset (rule 5).
    private func isHistory(_ tombstone: ShpindexPulledPref) -> Bool {
        guard let listedThroughRev else { return false }
        return tombstone.rev <= listedThroughRev
    }

    /// `422`: stop sending these entries; their values stay local.
    mutating func dropPending(_ ids: [ShpindexPrefEntryID]) {
        for id in ids {
            guard var entry = entries[id] else { continue }
            entry.pending = false
            entry.baseRev = 0
            entry.baseHadValue = nil
            entries[id] = entry
        }
    }

    // MARK: - Lookup (§23.3)

    func resolve(_ descriptor: ShpindexPrefDescriptor, deviceType: ShpindexPrefDeviceType) -> ShpindexPrefResolution {
        var sawEntry = false
        for scope in descriptor.lookupScopes(for: deviceType) {
            guard let entry = entries[ShpindexPrefEntryID(scope: scope, key: descriptor.key)] else { continue }
            sawEntry = true
            if let value = entry.value, let valid = descriptor.validate(value) { return .value(valid) }
        }
        return sawEntry ? .defaultValue : .unset
    }

    /// Bounds on untrusted rows: key grammar, scope shape, value size and depth.
    static func isAcceptable(_ row: ShpindexPulledPref) -> Bool {
        guard ShpindexPrefCatalog.isValidKey(row.key), isValidScope(row.scope), row.rev >= 0 else { return false }
        if row.deleted { return true }
        guard let value = row.value, value != .null else { return false }
        return value.nestingDepth <= maxNesting && value.encodedSize <= maxValueBytes
    }

    static func isValidScope(_ scope: String) -> Bool {
        if scope == "global" { return true }
        guard scope.hasPrefix("device_type:") else { return false }
        let type = scope.dropFirst("device_type:".count)
        guard let first = type.first, ("a"..."z").contains(first), type.count <= 32 else { return false }
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789_")
        return type.allSatisfy { allowed.contains($0) }
    }
}
