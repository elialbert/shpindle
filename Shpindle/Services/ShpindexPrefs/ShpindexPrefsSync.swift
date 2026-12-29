// Purpose: Task 0111 — client side of Shpindex preference sync (spec §23.8).
// Watches the catalog's UserDefaults keys for local edits, sends them with
// `PATCH /v1/prefs` before each feed pull, takes `pref` rows from the feed, runs
// the first-use `GET /v1/prefs`, and applies pulled values only at the next book
// open or app foreground.
//
// Key decisions:
// - One engine per sync coordinator, state partitioned per account (§16.9) and
//   persisted as JSON in the coordinator's defaults.
// - Local edits are found by diffing the catalog's values against the last seen
//   snapshot on every UserDefaults change: every writer (stores, @AppStorage,
//   the library) is covered without touching them.
// - Network errors here never fail the ink/annotation sync; only 401 and
//   Retry-After are passed up so the coordinator handles them as usual.
// - The "Sync settings" toggle (`enabledKey`, local, default on) stops
//   recording, sending and applying; turning it back on reruns first use.
//
// @coordinates-with: ShpindexPrefCatalog.swift, ShpindexPrefsState.swift,
//   ShpindexPrefsWire.swift, ShpindexInkSyncClient.swift, ShpindexSyncCoordinator.swift

import Foundation
import OSLog

/// Authenticated access to the account's server, built by the sync client.
struct ShpindexPrefsHTTP: Sendable {
    let baseURL: URL
    let token: String
    let transport: any ShpindexHTTPTransport

    func send(_ method: String, _ path: String, body: Data? = nil) async throws -> ShpindexHTTPResponse {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw ShpindexSyncError.invalidURL(baseURL.absoluteString)
        }
        let base = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = base + path
        guard let url = components.url else { throw ShpindexSyncError.invalidURL(path) }
        var headers = ["Authorization": "Bearer \(token)", "Accept": "application/json"]
        if body != nil { headers["Content-Type"] = "application/json" }
        return try await Self.receiveCapped(ShpindexHTTPRequest(method: method, url: url, headers: headers, body: body),
                                            over: transport)
    }

    /// Reads the response through the transport's streaming `receive` and refuses it
    /// the moment it passes `maxResponseBytes` (declared or counted), so an oversized
    /// body is never buffered whole (task 0137).
    @MainActor static func receiveCapped(_ request: ShpindexHTTPRequest, over transport: any ShpindexHTTPTransport) async throws -> ShpindexHTTPResponse {
        let collector = PrefsBodyCollector(limit: ShpindexPrefsSync.maxResponseBytes)
        try await transport.receive(request) { event in try collector.take(event) }
        guard let head = collector.head else { throw ShpindexSyncError.invalidHTTPResponse }
        return ShpindexHTTPResponse(statusCode: head.statusCode, headers: head.headers, body: collector.body)
    }
}

/// Accumulates a streamed response, throwing as soon as it exceeds `limit` bytes.
@MainActor
private final class PrefsBodyCollector {
    let limit: Int
    private(set) var head: ShpindexHTTPResponse?
    private(set) var body = Data()

    init(limit: Int) { self.limit = limit }

    func take(_ event: ShpindexStreamEvent) throws {
        switch event {
        case .response(let response):
            head = response
            if let declared = response.header("Content-Length").flatMap({ Int($0) }), declared > limit {
                throw ShpindexSyncError.decodingError("prefs response too large")
            }
            // The body arrives as `.bytes` events only (the default `receive` also
            // repeats it inside the response, which must not be counted twice).
        case .bytes(let chunk):
            guard body.count + chunk.count <= limit else {
                throw ShpindexSyncError.decodingError("prefs response too large")
            }
            body.append(chunk)
        }
    }
}

@MainActor
final class ShpindexPrefsSync {
    /// Local per-device switch, shown as Settings › Sync settings. Absent means on.
    static let enabledKey = "shpindex.syncSettings"
    static let stateKeyPrefix = "shpindex.prefs."
    /// Posted after staged values were written to UserDefaults.
    static let didApplyNotification = Notification.Name("ShpindexPrefsDidApply")

    enum ApplyReason: String, Sendable {
        case foreground
        case bookOpen
    }

    private static let logger = TailLogger(subsystem: "com.elialbert.shpindle", category: "ShpindexPrefs")

    private let prefsDefaults: UserDefaults
    private let stateDefaults: UserDefaults
    private let durableFile: ShpindexPrefsDurableFile?
    /// The in-memory state may be ahead of stable storage; cleared only by a successful
    /// durable write. Starts true: a loaded state may have come from UserDefaults alone.
    private var notYetDurable = true
    private let deviceType: ShpindexPrefDeviceType
    private let descriptors: [ShpindexPrefDescriptor]
    private let isBookOpen: @MainActor () -> Bool
    private var observer: (any NSObjectProtocol)?
    private var lastSeen: [String: ShpindexJSONValue] = [:]
    private var isApplying = false
    private var wasEnabled = true
    private var supportedServers: [URL: Bool] = [:]
    /// Called after a local edit is recorded; the coordinator debounces a sync.
    var onLocalChange: (@MainActor () -> Void)?

    private(set) var accountKey: String?
    private(set) var state = ShpindexPrefsState()

    var isEnabled: Bool { prefsDefaults.object(forKey: Self.enabledKey) as? Bool ?? true }

    /// Task 0218: edits not yet accepted by the server (the Settings status line).
    var pendingCount: Int {
        guard isEnabled, accountKey != nil else { return 0 }
        return state.pendingChanges(limit: .max).count
    }

    init(
        prefsDefaults: UserDefaults = .standard,
        stateDefaults: UserDefaults = .standard,
        durableFile: ShpindexPrefsDurableFile? = nil,
        deviceType: ShpindexPrefDeviceType,
        descriptors: [ShpindexPrefDescriptor] = ShpindexPrefCatalog.all,
        isBookOpen: @escaping @MainActor () -> Bool = { ReaderOpenBooks.isAnyOpen },
        observeDefaults: Bool = true
    ) {
        self.prefsDefaults = prefsDefaults
        self.stateDefaults = stateDefaults
        self.durableFile = durableFile
        self.deviceType = deviceType
        self.descriptors = descriptors.filter { !ShpindexPrefCatalog.isNeverSynced($0.key) }
        self.isBookOpen = isBookOpen
        lastSeen = snapshot()
        wasEnabled = isEnabled
        if observeDefaults {
            // Not `queue: .main`, which makes off-main defaults writes wait (0163).
            observer = NotificationCenter.default.addMainActorObserver(
                forName: UserDefaults.didChangeNotification
            ) { [weak self] in
                self?.localDefaultsDidChange()
            }
        }
    }

    // MARK: - Account

    /// The signed-in account, or nil when signed out. Loads that account's state.
    func setAccount(_ key: String?) {
        guard key != accountKey else { return }
        accountKey = key
        state = key.flatMap(loadState) ?? ShpindexPrefsState()
        reconcileUnrecordedEdits()
        lastSeen = snapshot()
    }

    /// Task 0137: an edit reaches UserDefaults before the engine records it as
    /// pending, so a crash in between loses it (the restart's snapshot already holds
    /// the new value and sees no change). On load, a setting that differs from what
    /// the stored state says it should be, with no pending entry and nothing staged
    /// to apply, is an unsent edit: queue it again.
    private func reconcileUnrecordedEdits() {
        // Only the account that owns the local values can have unsent edits: a reset
        // on sign-out leaves no owner and is not an edit (review #119 round 2).
        guard isEnabled, let accountKey, state.initialLoadDone,
              prefsDefaults.string(forKey: Self.localOwnerKey) == accountKey,
              let seeded = state.seededKeys else { return }
        var requeued = 0
        // Keys not yet seeded are offered by `seedNewKeys`, after reading the server.
        for descriptor in descriptors where seeded.contains(descriptor.key) {
            let id = ShpindexPrefEntryID(scope: descriptor.scope(for: deviceType), key: descriptor.key)
            if state.staged.contains(descriptor.key) {
                // A remote value waits to be applied. A local value that is neither what
                // we last saw nor what is staged was edited while it waited: the edit is
                // newer than the staged value, so it supersedes it (`recordLocal` unstages).
                guard let seen = state.localBaseline?[descriptor.key] else { continue }
                let local = descriptor.read(prefsDefaults)
                var staged: ShpindexJSONValue?
                switch state.resolve(descriptor, deviceType: deviceType) {
                case .value(let value): staged = value
                case .defaultValue: staged = descriptor.defaultValue
                case .unset: break
                }
                guard local != seen, local != staged else { continue }
                recordEdit(descriptor, value: local)
                requeued += 1
                continue
            }
            if state.entries[id]?.pending == true { continue }
            let expected: ShpindexJSONValue
            switch state.resolve(descriptor, deviceType: deviceType) {
            case .value(let value): expected = value
            case .defaultValue:
                // A value this version cannot read is never overwritten (§23.3).
                let unreadable = descriptor.lookupScopes(for: deviceType).contains {
                    state.entries[ShpindexPrefEntryID(scope: $0, key: descriptor.key)]?.value != nil
                }
                if unreadable { continue }
                expected = descriptor.defaultValue
            case .unset:
                expected = descriptor.defaultValue
            }
            let local = descriptor.read(prefsDefaults)
            guard local != expected else { continue }
            // An acknowledged edit of this device's own scope can be shadowed by another
            // scope's value (a device-type override of a global key): not an unsent edit.
            if let own = state.entries[id], !own.pending, local == (own.value ?? descriptor.defaultValue) { continue }
            recordEdit(descriptor, value: local)
            requeued += 1
        }
        guard requeued > 0 else { return }
        saveState()
        Self.logger.notice("Prefs: \(requeued, privacy: .public) unrecorded local edit(s) re-queued")
    }

    /// A real sign-in (§23.8 rule 8): read the server's preferences again. Local
    /// settings that came from a different account are first reset to defaults,
    /// so the new account never runs on (or uploads) another account's values.
    func accountDidSignIn(_ key: String) {
        if let owner = prefsDefaults.string(forKey: Self.localOwnerKey), owner != key {
            resetLocalToDefaults(reason: "sign-in to another account")
        }
        setAccount(key)
        state.initialLoadDone = false
        saveState()
    }

    /// Sign-out: the account's synced settings leave the device with it. They are
    /// reset to defaults (not recorded as edits) and come back from the server at
    /// the next sign-in (review #119 round 2).
    func accountDidSignOut() {
        setAccount(nil)
        if prefsDefaults.string(forKey: Self.localOwnerKey) != nil {
            resetLocalToDefaults(reason: "sign-out")
        }
    }

    /// Writes every catalog key back to its built-in default without recording
    /// local edits, and marks the local values as owned by no account.
    private func resetLocalToDefaults(reason: String) {
        isApplying = true
        var written: [String] = []
        for descriptor in descriptors where descriptor.read(prefsDefaults) != descriptor.defaultValue {
            descriptor.write(descriptor.defaultValue, prefsDefaults)
            written.append(descriptor.key)
        }
        prefsDefaults.removeObject(forKey: Self.localOwnerKey)
        isApplying = false
        lastSeen = snapshot()
        Self.logger.notice("Prefs reset to defaults (\(reason, privacy: .public)): \(written.joined(separator: ","), privacy: .public)")
        if !written.isEmpty { NotificationCenter.default.post(name: Self.didApplyNotification, object: written) }
    }

    // MARK: - Local edits

    /// Diffs the catalog keys against the last snapshot and records each change.
    func localDefaultsDidChange() {
        let enabled = isEnabled
        if enabled != wasEnabled {
            // Set first: saving state below posts another change notification.
            wasEnabled = enabled
            if enabled, accountKey != nil {
                // Turning sync back on is a fresh first use: the server's values win.
                state.initialLoadDone = false
                saveState()
            }
        }
        guard !isApplying else { return }
        let current = snapshot()
        guard current != lastSeen else { return }
        let previous = lastSeen
        lastSeen = current
        guard enabled, accountKey != nil else { return }
        var recorded = 0
        for descriptor in descriptors {
            guard let value = current[descriptor.key], value != previous[descriptor.key] else { continue }
            recordEdit(descriptor, value: value)
            recorded += 1
        }
        guard recorded > 0 else { return }
        saveState()
        Self.logger.notice("Prefs: \(recorded, privacy: .public) local change(s) pending")
        onLocalChange?()
    }

    private func recordEdit(_ descriptor: ShpindexPrefDescriptor, value: ShpindexJSONValue) {
        // Back to the built-in default is a reset (§23.8 rule 9): a tombstone,
        // so other devices fall back to their own lookup chain.
        let isReset = value == descriptor.defaultValue
        state.recordLocal(ShpindexPrefEntryID(scope: descriptor.scope(for: deviceType), key: descriptor.key),
                          value: isReset ? nil : value)
        // A reset falls back like it does on other devices (own device type,
        // then global): if that gives another value, apply it at the next
        // permitted boundary (review #119 round 2).
        if isReset, case .value(let fallback) = state.resolve(descriptor, deviceType: deviceType), fallback != value {
            state.staged.insert(descriptor.key)
        }
        noteLocalOwner()
    }

    private func snapshot() -> [String: ShpindexJSONValue] {
        Dictionary(uniqueKeysWithValues: descriptors.map { ($0.key, $0.read(prefsDefaults)) })
    }

    // MARK: - Which account the local values came from

    /// The account whose synced values the catalog keys in UserDefaults hold:
    /// absent on a device that never synced, `mixedOwner` once values from more
    /// than one account have been there.
    static let localOwnerKey = "shpindex.prefs.localOwner"
    static let mixedOwner = "*mixed*"

    /// First-use seeding is allowed only on a pristine device or for the account
    /// that already owns the local values.
    var localValuesBelongToCurrentAccount: Bool {
        guard let accountKey else { return false }
        let owner = prefsDefaults.string(forKey: Self.localOwnerKey)
        return owner == nil || owner == accountKey
    }

    private func noteLocalOwner() {
        guard let accountKey else { return }
        let owner = prefsDefaults.string(forKey: Self.localOwnerKey)
        guard owner != accountKey, owner != Self.mixedOwner else { return }
        prefsDefaults.set(owner == nil ? accountKey : Self.mixedOwner, forKey: Self.localOwnerKey)
    }

    // MARK: - Sync hooks (called by ShpindexInkSyncClient)

    /// Before the feed pull (§23.8 rule 4): first-use read, then send pending edits.
    func syncBeforePull(_ http: ShpindexPrefsHTTP) async throws {
        guard isEnabled, accountKey != nil else { return }
        do {
            guard try await serverSupportsPrefs(http) else {
                Self.logger.notice("Prefs: server does not advertise prefs; \(self.state.pendingChanges().count, privacy: .public) kept pending")
                return
            }
            if !state.initialLoadDone { try await initialLoad(http) } else { try await seedNewKeys(http) }
            try await pushPending(http)
        } catch let error as ShpindexSyncError {
            if case .retryAfter = error { throw error }
            if error == .unauthorized { throw error }
            Self.logger.error("Prefs sync failed: \(error.shpindexLogSummary, privacy: .public)")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            Self.logger.error("Prefs sync failed: \(error.shpindexLogSummary, privacy: .public), \(self.state.pendingChanges().count, privacy: .public) kept pending")
            // Task 0218: an unreachable server fails the feed pull too; ending the cycle
            // here saves waiting out a second timeout. The edits stay pending.
            if error.isShpindexUnreachable { throw error }
        }
    }

    /// `pref` rows from one feed page (§23.7).
    /// Returns false when the state could not be made durable: the caller must then
    /// not commit the feed cursor (task 0137).
    @discardableResult
    func receiveFeed(_ rows: [ShpindexPulledPref], epoch: String) -> Bool {
        guard isEnabled, accountKey != nil else { return true }
        let applied = rows.reduce(0) { count, row in count + (state.applyPulled(row) ? 1 : 0) }
        // Rows already in memory (an unchanged or retried page) may never have reached
        // stable storage: a failed durable write, or a plain save. Write again until one
        // succeeds, so the cursor never advances over unsaved state.
        var durable = true
        if state.epoch != epoch || applied > 0 {
            state.epoch = epoch
            durable = saveState(durably: true)
        } else if notYetDurable {
            durable = saveState(durably: true)
        }
        if applied > 0 { Self.logger.notice("Prefs pull: \(applied, privacy: .public) staged") }
        return durable
    }

    /// The full feed snapshot of a §9 resync. After an epoch change local entries
    /// are kept and resent; otherwise the snapshot replaces synced entries.
    @discardableResult
    func receiveSnapshot(_ rows: [ShpindexPulledPref], epoch: String, epochChanged: Bool) -> Bool {
        guard isEnabled, accountKey != nil else { return true }
        if epochChanged {
            state.rebaseAfterEpochChange(with: rows, epoch: epoch)
        } else {
            state.replaceAll(with: rows, epoch: epoch, retaining: retention)
        }
        let durable = saveState(durably: true)
        Self.logger.notice("Prefs resync: \(rows.count, privacy: .public) rows, epoch changed \(epochChanged, privacy: .public)")
        return durable
    }

    // MARK: - Apply (§23.8 rule 2)

    var hasStagedChanges: Bool { !state.staged.isEmpty }

    /// Writes staged values into UserDefaults. Never while a book is open: at
    /// foreground with a book on screen the values wait for the next open.
    @discardableResult
    func applyStaged(reason: ApplyReason) -> Bool {
        guard isEnabled, accountKey != nil, !state.staged.isEmpty else { return false }
        if reason == .foreground, isBookOpen() {
            Self.logger.notice("Prefs apply deferred: a book is open")
            return false
        }
        isApplying = true
        defer { isApplying = false }
        var written: [String] = []
        for key in state.staged.sorted() {
            guard let descriptor = descriptors.first(where: { $0.key == key }) else { continue }
            let target: ShpindexJSONValue
            switch state.resolve(descriptor, deviceType: deviceType) {
            case .value(let value): target = value
            case .defaultValue: target = descriptor.defaultValue
            case .unset: continue
            }
            guard descriptor.read(prefsDefaults) != target else { continue }
            descriptor.write(target, prefsDefaults)
            written.append(key)
        }
        // The resets are in UserDefaults now: their tombstones are no longer needed.
        state.pruneTombstones(for: state.staged, retaining: retention)
        state.staged.removeAll()
        if !written.isEmpty { noteLocalOwner() }
        saveState()
        lastSeen = snapshot()
        Self.logger.notice("Prefs apply (\(reason.rawValue, privacy: .public)): \(written.joined(separator: ","), privacy: .public)")
        if !written.isEmpty { NotificationCenter.default.post(name: Self.didApplyNotification, object: written) }
        return !written.isEmpty
    }

    /// The coordinator read `GET /v1/server` at sign-in: no need to ask again.
    func noteServerFeatures(_ server: URL, features: [String]) {
        supportedServers[server] = features.contains("prefs")
    }

    // MARK: - HTTP

    private func serverSupportsPrefs(_ http: ShpindexPrefsHTTP) async throws -> Bool {
        if let known = supportedServers[http.baseURL] { return known }
        let response = try await http.send("GET", "/v1/server")
        try Self.checkCommon(response)
        guard (200..<300).contains(response.statusCode) else { return false }
        let info = try? JSONDecoder().decode(ShpindexServerFeatures.self, from: response.body)
        let supported = info?.features?.contains("prefs") ?? false
        supportedServers[http.baseURL] = supported
        return supported
    }

    /// §23.8 rule 8: adopt the server's entries (staged), then queue every local
    /// value changed from its default that the server lacks, with base_rev 0.
    private func initialLoad(_ http: ShpindexPrefsHTTP) async throws {
        let rows = try await fetchAll(http)
        state.replaceAll(with: rows.items, epoch: rows.epoch, headRev: rows.headRev, retaining: retention)
        // Only this account's own local values may seed its server (review #119):
        // values applied from another account stay local and are never uploaded.
        let mayUpload = localValuesBelongToCurrentAccount
        let seeded = mayUpload ? seedLocalValues(for: descriptors) : 0
        state.seededKeys = Set(descriptors.map(\.key))
        noteLocalOwner()
        state.initialLoadDone = true
        saveState()
        Self.logger.notice("Prefs first use: \(rows.items.count, privacy: .public) from server, \(seeded, privacy: .public) local to upload, seeding \(mayUpload ? "allowed" : "skipped: local values from another account", privacy: .public)")
    }

    /// Offers local values to the server for every key `descriptors` holds.
    /// Any server entry, even one this version cannot read or a tombstone, is kept:
    /// never overwritten unless the user changes it (§23.3). Returns the count.
    private func seedLocalValues(for keys: [ShpindexPrefDescriptor]) -> Int {
        var seeded = 0
        for descriptor in keys {
            let local = descriptor.read(prefsDefaults)
            guard local != descriptor.defaultValue,
                  state.resolve(descriptor, deviceType: deviceType) == .unset else { continue }
            state.recordLocal(ShpindexPrefEntryID(scope: descriptor.scope(for: deviceType), key: descriptor.key),
                              value: local)
            seeded += 1
        }
        return seeded
    }

    /// Upgrade path: keys added to the catalog after this account's first use
    /// (e.g. `tts.*`) already hold local values that `lastSeen` treats as
    /// unchanged, so they would never upload. Read the server once; adopt what it
    /// has for those keys, and seed local values for the rest.
    private func seedNewKeys(_ http: ShpindexPrefsHTTP) async throws {
        let known = state.seededKeys
        let fresh = descriptors.filter { !(known?.contains($0.key) ?? false) }
        // State saved before seededKeys existed: only the keys of the last release
        // (before 0119) were seeded, so treat the tts keys as new.
        let candidates = known == nil ? fresh.filter { $0.key.hasPrefix("tts.") } : fresh
        guard !candidates.isEmpty else {
            if known == nil { state.seededKeys = Set(descriptors.map(\.key)); saveState() }
            return
        }
        let rows = try await fetchAll(http)
        let keys = Set(candidates.map(\.key))
        for row in rows.items where keys.contains(row.key) { state.applyPulled(row) }
        // A row an older app cached without applying (it did not know the key) is
        // rejected above as already seen: stage every settled cached value so the
        // next apply writes it locally; only keys with no server value are seeded.
        for descriptor in candidates {
            let ids = descriptor.lookupScopes(for: deviceType).map { ShpindexPrefEntryID(scope: $0, key: descriptor.key) }
            let cached = ids.compactMap { state.entries[$0] }
            if !cached.isEmpty, !cached.contains(where: \.pending) { state.staged.insert(descriptor.key) }
        }
        let seeded = localValuesBelongToCurrentAccount ? seedLocalValues(for: candidates) : 0
        state.seededKeys = Set(descriptors.map(\.key))
        noteLocalOwner()
        saveState()
        Self.logger.notice("Prefs: \(keys.count, privacy: .public) new key(s), \(seeded, privacy: .public) local to upload")
    }

    private func fetchAll(_ http: ShpindexPrefsHTTP) async throws -> (items: [ShpindexPulledPref], epoch: String?, headRev: Int64?) {
        let response = try await http.send("GET", "/v1/prefs")
        try Self.checkCommon(response)
        guard (200..<300).contains(response.statusCode) else {
            throw response.failure(message: "prefs read failed")
        }
        do {
            let decoded = try JSONDecoder().decode(ShpindexPrefsGetResponse.self, from: response.body)
            return (decoded.prefs.items, decoded.epoch, decoded.headRev)
        } catch {
            throw ShpindexSyncError.decodingError(error.localizedDescription)
        }
    }

    /// Sends pending entries until none are left or a round makes no progress.
    private func pushPending(_ http: ShpindexPrefsHTTP) async throws {
        var recoveredEpoch = false
        for _ in 0..<4 {
            let sent = state.pendingChanges()
            guard !sent.isEmpty else { return }
            let body = try JSONEncoder().encode(ShpindexPrefsPatchRequest(epoch: state.epoch, changes: sent))
            let response = try await http.send("PATCH", "/v1/prefs", body: body)
            try Self.checkCommon(response)
            let problem = try? JSONDecoder().decode(ShpindexPrefsProblem.self, from: response.body)
            switch response.statusCode {
            case 200..<300:
                guard let decoded = try? JSONDecoder().decode(ShpindexPrefsPatchResponse.self, from: response.body) else {
                    throw ShpindexSyncError.decodingError("prefs patch response")
                }
                state.applyPatchSuccess(sent: sent, results: decoded.prefs)
                Self.logger.notice("Prefs push: sent \(sent.count, privacy: .public), applied")
            case 409:
                let rows = problem?.entity?.prefs?.items ?? []
                state.adoptConflicts(rows, sent: sent)
                Self.logger.notice("Prefs push: sent \(sent.count, privacy: .public), conflict \(rows.count, privacy: .public) adopted")
                if rows.isEmpty {
                    // Nothing to adopt: drop the named changes so the rest can go.
                    state.dropPending(problem?.changeIndices.compactMap { sent.indices.contains($0) ? sent[$0].id : nil } ?? [])
                }
            case 410:
                guard !recoveredEpoch else { return }
                recoveredEpoch = true
                let rows = try await fetchAll(http)
                state.rebaseAfterEpochChange(with: rows.items, epoch: rows.epoch, headRev: rows.headRev)
                Self.logger.notice("Prefs push: 410, rebased on epoch change")
            case 422:
                let named = problem?.changeIndices.compactMap { sent.indices.contains($0) ? sent[$0].id : nil } ?? []
                state.dropPending(named.isEmpty ? sent.map(\.id) : named)
                Self.logger.error("Prefs push: 422 \(problem?.errorCode ?? "validation_failed", privacy: .public), dropped \(named.isEmpty ? sent.count : named.count, privacy: .public) (kept locally)")
            default:
                saveState()
                throw response.failure(message: "prefs patch HTTP \(response.statusCode)")
            }
            saveState()
        }
    }

    /// 512 entries of at most 4 KiB plus envelope; anything larger is refused unread.
    static let maxResponseBytes = 4 * 1024 * 1024

    private static func checkCommon(_ response: ShpindexHTTPResponse) throws {
        if response.statusCode == 401 { throw ShpindexSyncError.unauthorized }
        if response.body.count > maxResponseBytes {
            throw ShpindexSyncError.decodingError("prefs response too large")
        }
        if response.statusCode == 429 || response.statusCode == 503 {
            throw response.failure(message: "prefs HTTP \(response.statusCode)")
        }
    }

    // MARK: - Persistence

    private func loadState(_ key: String) -> ShpindexPrefsState? {
        func decode(_ data: Data?) -> ShpindexPrefsState? {
            guard let data, data.count < 1_000_000 else { return nil }
            return try? JSONDecoder().decode(ShpindexPrefsState.self, from: data)
        }
        let fromDefaults = decode(stateDefaults.data(forKey: Self.stateKeyPrefix + key))
        let fromFile = decode(durableFile?.read(account: key))
        // UserDefaults may lag behind the file after a crash; the newer save wins.
        guard let fromFile else { return fromDefaults }
        guard let fromDefaults else { return fromFile }
        return (fromFile.saveGeneration ?? 0) > (fromDefaults.saveGeneration ?? 0) ? fromFile : fromDefaults
    }

    /// With `durably`, the state is also on stable storage when this returns true.
    @discardableResult
    private func saveState(durably: Bool = false) -> Bool {
        guard let accountKey else { return true }
        state.saveGeneration = (state.saveGeneration ?? 0) + 1
        state.localBaseline = lastSeen
        notYetDurable = true
        guard let data = try? JSONEncoder().encode(state) else { return false }
        stateDefaults.set(data, forKey: Self.stateKeyPrefix + accountKey)
        guard durably else { return true }
        guard let durableFile else {
            stateDefaults.synchronize()
            notYetDurable = false
            return true
        }
        let written = durableFile.write(data, account: accountKey)
        notYetDurable = !written
        return written
    }

    /// What pruning may remember: catalog keys, in the scopes this device edits or reads.
    private var retention: ShpindexPrefsState.Retention {
        ShpindexPrefsState.Retention(keys: Set(descriptors.map(\.key)), scopes: [deviceType.scope, "global"])
    }
}

private struct ShpindexServerFeatures: Decodable {
    let features: [String]?
}
