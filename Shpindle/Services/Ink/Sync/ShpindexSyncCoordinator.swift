import Foundation
import Observation
import OSLog
import SwiftUI

@MainActor
@Observable
final class ShpindexSyncCoordinator {
    typealias Sync = @MainActor () async throws -> Void
    typealias PrepareAccount = (String, Bool) async throws -> Bool
    typealias Delay = @Sendable (Duration) async throws -> Void
    /// Server book ids to download on a fresh device, or nil when the local library is not empty.
    typealias RestoreCandidates = @MainActor () async throws -> [String]?

    private static let accountKey = "shpindex.account"
    private static let devicesKey = "shpindex.devicesByAccount"
    private static let reLoginKey = "shpindex.requiresSignIn"
    private static let lastSyncKey = "shpindex.lastSync"
    private static let signedOutAccountNameKey = "shpindex.signedOutAccountName"
    /// Set once new-device restore has been evaluated; it never runs again (task 92).
    static let restoreEvaluatedKey = "shpindex.restoreEvaluated"
    /// Restore recent unfinished books on a fresh device. Absent means on.
    static let restoreEnabledKey = "shpindex.restoreRecentBooks"
    /// Books chosen for restore whose downloads are not yet queued. Kept until the
    /// library confirms with `restoreDidQueue()`, so a kill or a library that was not
    /// ready yet does not lose the restore (task 92 review P2-3).
    static let restorePendingIdsKey = "shpindex.restorePendingIds"
    /// Idle time before a saved reading position is pushed (booksync §16.5: at least 5 s).
    static let positionPushDebounce: Duration = .seconds(5)
    nonisolated static let reLoginMessage = "Signed out. Please sign in again."
    private static let logger = Logger(subsystem: "com.elialbert.shpindle", category: "ShpindexAccount")

    private(set) var librarySession = UUID()
    var libraryAccount: ShpindexAccount? {
        guard !isUpdatingAccount, !requiresSignIn else { return nil }
        return account
    }

    private(set) var account: ShpindexAccount?
    private(set) var serverName: String?
    private(set) var requiresSignIn: Bool
    private(set) var lastSync: Date?
    private(set) var lastError: String?
    private(set) var isUpdatingAccount = false
    private(set) var inkRevision = 0
    /// Server book ids the library should download for new-device restore. The
    /// library takes them with `takeRestoreBookIds()`.
    private(set) var pendingRestoreBookIds: [String] = []
    var pendingSignIn: (account: ShpindexAccount, token: String)?
    /// Uploads phone-imported books (task 0029). Set by the production initializer.
    private(set) var uploads: ShpindexBookUploader?
    /// Task 0188: diagnostics upload status and triggers.
    @ObservationIgnored var diagnostics: DiagnosticsUploadController?
    /// Honours device-library intents after launch and foreground syncs (task 0107).
    @ObservationIgnored private(set) var deviceLibrary: ShpindexDeviceLibrary?
    /// Syncs reader and library settings (task 0111, spec §23).
    @ObservationIgnored private(set) var prefs: ShpindexPrefsSync?
    /// A launch or foreground asked for a device-library pass after the next good sync.
    @ObservationIgnored private var libraryReconcileDue = false
    var needsInkResetConfirmation: Bool { pendingSignIn != nil && !isUpdatingAccount }
    var inkResetMessage: String {
        guard let pendingSignIn else { return "" }
        let previous = account?.displayName ?? defaults.string(forKey: Self.signedOutAccountNameKey)
            ?? "the previous account"
        return "Drawings already synced with \(previous) will be removed from this phone (they stay on that account). Drawings never synced will upload to \(pendingSignIn.account.username)."
    }
    var isSyncing: Bool { cycle != nil }

    private let defaults: UserDefaults
    let tokens: any ShpindexTokenStoring
    let transport: any ShpindexHTTPTransport
    private let makeSync: (URL, String) -> Sync
    private let delay: Delay
    private let jitter: () -> Double
    private let prepareAccount: PrepareAccount
    private let restoreCandidates: RestoreCandidates
    private let clock = ContinuousClock()
    @ObservationIgnored private var sync: Sync?
    @ObservationIgnored private var tokenDeletion: Task<Void, Never>?
    private var cycle: Task<Void, Never>?
    @ObservationIgnored private var editTimer: Task<Void, Never>?
    @ObservationIgnored private var positionTimer: Task<Void, Never>?
    @ObservationIgnored private var positionObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var annotationObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var readingStatsObserver: (any NSObjectProtocol)?
    /// Task 0180: reading sessions and status, kept per account (§24.1).
    @ObservationIgnored private var readingStats: ReadingStatsStore?
    @ObservationIgnored private var pending = false
    @ObservationIgnored private var retryAfter: ContinuousClock.Instant?
    @ObservationIgnored private var serverRetryAfter: [URL: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var pendingManual = false
    @ObservationIgnored private var consecutiveFailures = 0
    /// Task 0219: the in-app update list hears about sync failures, recovery and sign-out.
    @ObservationIgnored private var updateCenter: UpdateCenter?
    @ObservationIgnored private var directUploads: [UUID: Task<Void, any Error>] = [:]

    convenience init(
        store: PersistenceActor,
        defaults: UserDefaults = .standard,
        tokens: any ShpindexTokenStoring = ShpindexKeychain(),
        transport: any ShpindexHTTPTransport = URLSessionShpindexTransport(),
        prefsDefaults: UserDefaults = .standard,
        readingStats: ReadingStatsStore? = nil
    ) {
        // Task 0111: reader/library settings live in the app's defaults; the sync
        // state for them is kept with the account in the coordinator's defaults.
        let prefs = ShpindexPrefsSync(prefsDefaults: prefsDefaults, stateDefaults: defaults, durableFile: .appSupport(), deviceType: .current)
        self.init(defaults: defaults, tokens: tokens, transport: transport, makeSync: { url, token in
            let client = ShpindexInkSyncClient(
                baseURL: url, bearerToken: token, transport: transport, store: store, prefs: prefs,
                readingStats: readingStats
            )
            return { _ = try await client.syncAll() }
        }, prepareAccount: { key, reset in
            try await store.prepareInkSyncAccount(key, reset: reset)
        }, restoreCandidates: {
            try await store.positionRestoreBookIds(now: Date())
        })
        uploads = ShpindexBookUploader(sync: self, store: store)
        attachPrefs(prefs)
        if let readingStats { attachReadingStats(readingStats) }
        // Not `queue: .main`: PersistenceActor posts these off main, and must
        // not wait for the main thread (task 0163).
        positionObserver = NotificationCenter.default.addMainActorObserver(
            forName: .shpindexPositionDidChange
        ) { [weak self] in
            _ = self?.localPositionDidChange()
        }
        // Task 0095: a highlight, note or bookmark change syncs after the edit debounce (§16.5).
        annotationObserver = NotificationCenter.default.addMainActorObserver(
            forName: .shpindexAnnotationDidChange
        ) { [weak self] in
            _ = self?.localInkDidChange()
        }
        // Task 0180: a queued reading session or a status edit pushes after the edit debounce.
        readingStatsObserver = NotificationCenter.default.addMainActorObserver(
            forName: .readingStatsDidChange
        ) { [weak self] in
            _ = self?.localInkDidChange()
        }
    }

    /// Test seam: attaches an uploader built with test doubles.
    func attachUploads(_ uploader: ShpindexBookUploader) {
        uploads = uploader
    }

    /// Task 0219: the update center. Test seam too.
    func attachUpdateCenter(_ center: UpdateCenter) { updateCenter = center }

    /// Task 0111: preference sync for the signed-in account. Test seam too.
    func attachPrefs(_ engine: ShpindexPrefsSync) {
        prefs = engine
        engine.setAccount(requiresSignIn ? nil : account?.tokenKey)
        engine.onLocalChange = { [weak self] in _ = self?.localInkDidChange() }
    }

    /// Task 0180: the account reading-stats writes belong to now (nil signed
    /// out); any active one when this coordinator does not run the stats store.
    var readingStatsOwner: ReadingStatsOwner { readingStats == nil ? .active : .account(account?.tokenKey) }

    /// Task 0180: the reading-stats store follows the signed-in account. Test seam too.
    func attachReadingStats(_ stats: ReadingStatsStore) {
        readingStats = stats
        // A new store has no account. Only a known account is sent from here:
        // an unordered "no account" could land after `activate()` signs in.
        guard let key = account?.tokenKey else { return }
        Task { await stats.setAccount(key) }
    }

    func attachDeviceLibrary(_ library: ShpindexDeviceLibrary) {
        deviceLibrary = library
    }

    /// Runs an upload that `uploads` does not queue (a Kindle file), so that
    /// sign-out and a rejected token cancel its request in flight.
    func runUpload(_ operation: @escaping @MainActor () async throws -> Void) async throws {
        let id = UUID()
        let task = Task { try await operation() }
        directUploads[id] = task
        defer { directUploads[id] = nil }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    init(
        defaults: UserDefaults = .standard,
        tokens: any ShpindexTokenStoring,
        transport: any ShpindexHTTPTransport,
        makeSync: @escaping (URL, String) -> Sync,
        prepareAccount: @escaping PrepareAccount = { _, _ in true },
        restoreCandidates: @escaping RestoreCandidates = { nil },
        delay: @escaping Delay = { try await Task.sleep(for: $0) },
        jitter: @escaping () -> Double = { Double.random(in: 0.5...1) }
    ) {
        self.defaults = defaults
        self.tokens = tokens
        self.transport = transport
        self.makeSync = makeSync
        self.delay = delay
        self.jitter = jitter
        self.prepareAccount = prepareAccount
        self.restoreCandidates = restoreCandidates
        requiresSignIn = defaults.bool(forKey: Self.reLoginKey)
        lastSync = defaults.object(forKey: Self.lastSyncKey) as? Date

        if let data = defaults.data(forKey: Self.accountKey) {
            do {
                let saved = try JSONDecoder().decode(ShpindexAccount.self, from: data)
                account = saved
                serverName = saved.serverName
                if requiresSignIn { lastError = Self.reLoginMessage }
            } catch {
                lastError = "Unable to restore the saved sync account."
            }
        }
    }

    func signIn(server: String, username: String, password: String) async {
        guard !isUpdatingAccount, pendingSignIn == nil, account == nil || requiresSignIn else { return }
        isUpdatingAccount = true
        lastError = nil
        serverName = nil
        defer { isUpdatingAccount = false }

        do {
            let url = try ShpindexAccountAPI.serverURL(server)
            let username = username.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !username.isEmpty, !password.isEmpty else { throw ShpindexAccountError.missingCredentials }
            let info: ShpindexServerInfo = try await api.decode(ShpindexAccountAPI.request("GET", url, "/v1/server"), server: url)
            serverName = info.name
            guard info.supportsSyncProtocol(1) else { throw ShpindexAccountError.incompatibleProtocol }
            prefs?.noteServerFeatures(url, features: info.features)

            var devices = defaults.dictionary(forKey: Self.devicesKey) as? [String: String] ?? [:]
            if let account { devices[account.tokenKey] = account.deviceID }
            let credentials = try await api.login(server: url, username: username, password: password, devices: devices)
            let saved = ShpindexAccount(
                serverURL: url, serverName: info.name, userID: credentials.user.id.uuidString.lowercased(),
                username: credentials.user.username, deviceID: credentials.deviceId.uuidString.lowercased()
            )
            do {
                if try await prepareAccount(saved.tokenKey, false) {
                    try await activate(saved, token: credentials.token)
                } else {
                    pendingSignIn = (saved, credentials.token)
                }
            } catch {
                await api.revokeTemporaryToken(credentials.token, server: url)
                throw error
            }
        } catch {
            lastError = ShpindexAccountError.message(for: error)
        }
    }

    func confirmInkReset() async {
        guard !isUpdatingAccount, let pendingSignIn else { return }
        isUpdatingAccount = true
        defer { isUpdatingAccount = false }
        do {
            // The reset deletes every server link: first record those books as the
            // previous account's, so the new account never uploads them.
            try await uploads?.accountWillReset()
            guard try await prepareAccount(pendingSignIn.account.tokenKey, true) else { return }
            try await activate(pendingSignIn.account, token: pendingSignIn.token)
            self.pendingSignIn = nil
            inkRevision += 1
        } catch {
            self.pendingSignIn = nil
            await api.revokeTemporaryToken(pendingSignIn.token, server: pendingSignIn.account.serverURL)
            lastError = ShpindexAccountError.message(for: error)
        }
    }

    func cancelInkReset() async {
        guard !isUpdatingAccount, let pendingSignIn else { return }
        isUpdatingAccount = true
        defer { isUpdatingAccount = false }
        self.pendingSignIn = nil
        await api.revokeTemporaryToken(pendingSignIn.token, server: pendingSignIn.account.serverURL)
    }

    private func activate(_ saved: ShpindexAccount, token: String) async throws {
        let metadata = try JSONEncoder().encode(saved)
        // A rejected session's cycle may still be unwinding; left in place, it would
        // absorb the new session's first sync and then drop it.
        cycle?.cancel()
        await cycle?.value
        // A late delete of a rejected token must not erase the new one.
        await tokenDeletion?.value
        try await tokens.save(token, for: saved.tokenKey)
        defaults.set(metadata, forKey: Self.accountKey)
        defaults.removeObject(forKey: Self.signedOutAccountNameKey)
        var devices = defaults.dictionary(forKey: Self.devicesKey) as? [String: String] ?? [:]
        devices[saved.tokenKey] = saved.deviceID
        defaults.set(devices, forKey: Self.devicesKey)
        defaults.removeObject(forKey: Self.reLoginKey)
        if account?.tokenKey != saved.tokenKey {
            clearRestoreIds()
            lastSync = nil
            defaults.removeObject(forKey: Self.lastSyncKey)
        }
        librarySession = UUID()
        account = saved
        requiresSignIn = false
        lastError = nil
        retryAfter = nil
        consecutiveFailures = 0
        sync = makeSync(saved.serverURL, token)
        uploads?.accountDidSignIn(saved)
        prefs?.accountDidSignIn(saved.tokenKey)
        await readingStats?.setAccount(saved.tokenKey)
        await diagnostics?.accountDidChange()
    }

    func signOut() async {
        guard !isUpdatingAccount, let account else { return }
        librarySession = UUID()
        isUpdatingAccount = true    // before the await: a second signOut must not pass the guard
        defer { isUpdatingAccount = false }
        await diagnostics?.accountDidChange()    // the session ends now, not after the network calls below
        updateCenter?.accountDidSignOut()
        lastError = nil
        sync = nil
        pending = false
        editTimer?.cancel()
        positionTimer?.cancel()
        cycle?.cancel()
        libraryReconcileDue = false
        deviceLibrary?.cancel()
        // Before the first await: an import finishing its hash during one must not go on to send.
        let direct = Array(directUploads.values)
        direct.forEach { $0.cancel() }
        await cycle?.value
        await uploads?.stop()
        for upload in direct { _ = await upload.result }

        do {
            if let token = try await tokens.token(for: account.tokenKey) {
                try await api.logout(server: account.serverURL, token: token)
            }
        } catch {
            lastError = ShpindexAccountError.message(for: error)
        }
        do {
            try await tokens.delete(for: account.tokenKey)
            defaults.set(account.displayName, forKey: Self.signedOutAccountNameKey)
            self.account = nil
            clearRestoreIds()
            prefs?.accountDidSignOut()
            await readingStats?.setAccount(nil)
            requiresSignIn = false
            serverName = nil
            lastSync = nil
            defaults.removeObject(forKey: Self.accountKey)
            defaults.removeObject(forKey: Self.reLoginKey)
            defaults.removeObject(forKey: Self.lastSyncKey)
            await diagnostics?.accountDidChange()
        } catch {
            requiresSignIn = true
            defaults.set(true, forKey: Self.reLoginKey)
            lastError = ShpindexAccountError.keychain.userMessage
        }
    }

    /// `reconcileLibrary`: launch and foreground (§21.6 D8) also run a device-library
    /// pass once the sync cycle succeeds.
    @discardableResult
    func requestSync(manual: Bool = false, reconcileLibrary: Bool = false) -> Task<Void, Never>? {
        if reconcileLibrary, deviceLibrary != nil { libraryReconcileDue = true }
        // Book uploads ride the same triggers: launch, foreground, sign-in, manual sync.
        uploads?.resume()
        return requestInkSync(manual: manual)
    }

    /// Ink sync alone. The uploader uses it after linking books, so finishing an
    /// upload never restarts the uploader.
    @discardableResult
    func requestInkSync(manual: Bool = false) -> Task<Void, Never>? {
        guard !isUpdatingAccount, pendingSignIn == nil, !requiresSignIn, let account else { return nil }
        if let deadline = serverRetryAfter[account.serverURL], clock.now < deadline {
            if manual { lastError = ShpindexAccountError.serverRetryPending.userMessage }
            Self.logger.notice("Sync skipped: server asked to retry later")
            return nil
        }
        if !manual, let retryAfter, clock.now < retryAfter {
            Self.logger.notice("Sync skipped: backing off after \(self.consecutiveFailures, privacy: .public) failures")
            return nil
        }
        if let cycle {
            pending = true
            pendingManual = pendingManual || manual
            return cycle
        }
        let task = Task { await runCycles(for: account) }
        cycle = task
        return task
    }

    @discardableResult
    func localInkDidChange() -> Task<Void, Never>? {
        guard let reason = skipReason else {
            editTimer?.cancel()
            return scheduleInkSync()
        }
        Self.logger.notice("Annotation sync skipped: \(reason, privacy: .public)")
        return nil
    }

    /// Why a local change cannot be synced now, or nil when it can.
    private var skipReason: String? {
        if account == nil { return "signed out" }
        if requiresSignIn { return "needs sign-in" }
        if isUpdatingAccount { return "account change in progress" }
        return nil
    }

    private func scheduleInkSync() -> Task<Void, Never>? {
        let task = Task { [weak self, delay] in
            do {
                try await delay(.seconds(3))
                try Task.checkCancellation()
                self?.editTimer = nil
                await self?.requestSync()?.value
            } catch is CancellationError {
                return
            } catch {
                Self.logger.error("Ink sync debounce failed")
            }
        }
        editTimer = task
        return task
    }

    /// A linked book's reading position was saved. Pushes after
    /// `positionPushDebounce` of quiet (booksync §16.5).
    @discardableResult
    func localPositionDidChange() -> Task<Void, Never>? {
        if let reason = skipReason {
            Self.logger.notice("Position sync skipped: \(reason, privacy: .public)")
            return nil
        }
        positionTimer?.cancel()
        let task = Task { [weak self, delay] in
            do {
                try await delay(Self.positionPushDebounce)
                try Task.checkCancellation()
                self?.positionTimer = nil
                await self?.requestInkSync()?.value
            } catch is CancellationError {
                return
            } catch {
                Self.logger.error("Position sync debounce failed")
            }
        }
        positionTimer = task
        return task
    }

    /// Leaving the book or backgrounding the app (booksync §16.5): skips the rest of
    /// the debounce and syncs now, so another device sees the latest position.
    /// `force` syncs even with no debounce pending; the reader uses it right after
    /// its final save, whose change notification may still be queued on main.
    @discardableResult
    func flushPendingPush(reason: String, force: Bool) -> Task<Void, Never>? {
        // Task 0145: an open reader flushes itself (forced, after its final save) on
        // background; the app-level flush would start a second cycle for the same move.
        if !force, reason == Self.appBackgroundReason, backgroundFlushers > 0 { return nil }
        let pending = positionTimer != nil || editTimer != nil
        guard force || pending else { return nil }
        if let skip = skipReason {
            Self.logger.notice("Push flush (\(reason, privacy: .public)) skipped: \(skip, privacy: .public)")
            return nil
        }
        positionTimer?.cancel()
        positionTimer = nil
        editTimer?.cancel()
        editTimer = nil
        Self.logger.notice("Push flush: \(reason, privacy: .public), debounce pending \(pending, privacy: .public)")
        return requestInkSync()
    }

    static let appBackgroundReason = "app background"
    /// Open readers that flush on background themselves.
    /// A reader that goes away without unregistering (its view torn down before
    /// `onDisappear`) must not keep the app-level flush standing down: when it names
    /// an `owner`, its entry lapses once the owner is released.
    private struct Flusher { weak var owner: AnyObject?; let hasOwner: Bool }
    private var flushers: [UUID: Flusher] = [:]
    var backgroundFlushers: Int {
        flushers = flushers.filter { !$0.value.hasOwner || $0.value.owner != nil }
        return flushers.count
    }
    func registerBackgroundFlusher(_ id: UUID, owner: AnyObject? = nil) {
        flushers[id] = Flusher(owner: owner, hasOwner: owner != nil)
    }
    func unregisterBackgroundFlusher(_ id: UUID) { flushers[id] = nil }

    /// Restore ids belong to the account that chose them.
    private func clearRestoreIds() {
        pendingRestoreBookIds = []
        defaults.removeObject(forKey: Self.restorePendingIdsKey)
    }

    /// Hands the restore list to the library; later calls return [] until the next
    /// sync re-offers it. The ids stay persisted until `restoreDidQueue()`.
    func takeRestoreBookIds() -> [String] {
        let ids = pendingRestoreBookIds
        pendingRestoreBookIds = []
        return ids
    }

    /// The library queued the restore downloads: restore is done for this device.
    /// `retrying`: ids whose book lookup failed. They stay pending (persisted, and
    /// re-offered after the next sync) and restore is not yet done; only the ids that
    /// were handled are cleared.
    /// `session` is the `librarySession` the restore started under; a result that
    /// finishes after sign-out or an account switch is discarded so it cannot write
    /// the old account's ids back.
    func restoreDidQueue(retrying: [String] = [], session: UUID? = nil) {
        if let session, session != librarySession { return }
        if retrying.isEmpty {
            defaults.removeObject(forKey: Self.restorePendingIdsKey)
            defaults.set(true, forKey: Self.restoreEvaluatedKey)
        } else {
            defaults.set(retrying, forKey: Self.restorePendingIdsKey)
        }
    }

    /// After a successful sync, picks recent unfinished books to download when the
    /// device has no local library. Runs once per device: the flag is set when
    /// nothing is chosen, or once the library has queued the chosen downloads, so
    /// deleting the books never re-triggers it. Until then the chosen ids are
    /// persisted and re-offered after every successful sync, without re-selecting.
    private func evaluateRestoreIfNeeded() async {
        guard !defaults.bool(forKey: Self.restoreEvaluatedKey) else { return }
        if let saved = defaults.stringArray(forKey: Self.restorePendingIdsKey), !saved.isEmpty {
            if pendingRestoreBookIds.isEmpty {
                Self.logger.notice("Restore: re-offering \(saved.count, privacy: .public) books not yet queued")
                pendingRestoreBookIds = saved
            }
            return
        }
        let enabled = defaults.object(forKey: Self.restoreEnabledKey) as? Bool ?? true
        guard enabled else {
            defaults.set(true, forKey: Self.restoreEvaluatedKey)
            Self.logger.notice("Restore: turned off")
            return
        }
        do {
            guard let ids = try await restoreCandidates() else {
                defaults.set(true, forKey: Self.restoreEvaluatedKey)
                Self.logger.notice("Restore: skipped, local library not empty")
                return
            }
            Self.logger.notice("Restore: \(ids.count, privacy: .public) recent unfinished books to download")
            guard !ids.isEmpty else {
                defaults.set(true, forKey: Self.restoreEvaluatedKey)
                return
            }
            defaults.set(ids, forKey: Self.restorePendingIdsKey)
            pendingRestoreBookIds = ids
        } catch {
            Self.logger.error("Restore: selection failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func runCycles(for account: ShpindexAccount) async {
        defer {
            cycle = nil
            pending = false
            pendingManual = false
        }
        if sync == nil {
            do {
                let token = try await tokens.token(for: account.tokenKey)
                guard !Task.isCancelled else { return }
                guard let token else {
                    await markUnauthorized()
                    return
                }
                sync = makeSync(account.serverURL, token)
            } catch {
                guard !Task.isCancelled else { return }
                lastError = ShpindexAccountError.message(for: error)
                return
            }
        }
        do {
            guard try await prepareAccount(account.tokenKey, false) else {
                guard !Task.isCancelled else { return }
                await markUnauthorized(message: "Sign in again to review the ink sync reset.")
                return
            }
        } catch {
            guard !Task.isCancelled else { return }
            lastError = ShpindexAccountError.message(for: error)
            return
        }
        repeat {
            pending = false
            pendingManual = false
            guard let sync, !Task.isCancelled else { return }
            let trace = ReaderPerformance(.inkSync, includesBook: false)
            var synced = false
            defer { trace.finish(completed: synced) }
            do {
                try await sync()
                trace.mark("syncReturned")
                guard !Task.isCancelled else { return }
                synced = true
                lastSync = Date()
                defaults.set(lastSync, forKey: Self.lastSyncKey)
                lastError = nil
                retryAfter = nil
                consecutiveFailures = 0
                inkRevision += 1
                updateCenter?.syncSucceeded()
                await evaluateRestoreIfNeeded()
                if libraryReconcileDue, !pending {
                    libraryReconcileDue = false
                    deviceLibrary?.requestReconcile()
                }
            } catch {
                // A cycle may have applied pull pages before a later request fails.
                inkRevision += 1
                guard !Task.isCancelled else { return }
                if (error as? ShpindexSyncError) == .unauthorized {
                    await markUnauthorized()
                } else if recordServerRetry(error, server: account.serverURL) {
                    lastError = ShpindexAccountError.message(for: error)
                    updateCenter?.syncFailed()
                } else {
                    lastError = ShpindexAccountError.message(for: error)
                    updateCenter?.syncFailed()
                    consecutiveFailures = min(consecutiveFailures + 1, 6)
                    let backoff = Double(5 * (1 << consecutiveFailures)) * jitter()
                    retryAfter = clock.now.advanced(by: .seconds(backoff))
                    if pendingManual { continue }
                }
                return
            }
        } while pending
    }

    /// State changes at once; returns after the rejected token is deleted.
    private func markUnauthorized(message: String = reLoginMessage) async {
        librarySession = UUID()
        sync = nil
        cycle?.cancel()
        editTimer?.cancel()
        positionTimer?.cancel()
        uploads?.cancel()
        directUploads.values.forEach { $0.cancel() }
        libraryReconcileDue = false
        deviceLibrary?.cancel()
        requiresSignIn = true
        defaults.set(true, forKey: Self.reLoginKey)
        lastError = message
        await diagnostics?.accountDidChange()
        guard let key = account?.tokenKey else { return }
        let deletion = Task { [tokens] in
            do {
                try await tokens.delete(for: key)
            } catch {
                Self.logger.error("Could not delete the invalid sync token from Keychain")
            }
        }
        tokenDeletion = deletion
        await deletion.value
    }

    func checkLibrarySession(_ session: UUID) throws {
        try Task.checkCancellation()
        guard session == librarySession, libraryAccount != nil else {
            throw ShpindexLibraryError.notSignedIn
        }
    }

    func readLibrary(
        session: UUID, path: String, query: [URLQueryItem] = [], headers: [String: String] = [:]
    ) async throws -> ShpindexHTTPResponse {
        try await sendLibrary(session: session, method: "GET", path: path, query: query, headers: headers)
    }

    /// Sends one request for `session` with the account's token, only to the account's server.
    func sendLibrary(
        session: UUID, method: String, path: String, query: [URLQueryItem] = [],
        headers: [String: String] = [:], body: Data? = nil
    ) async throws -> ShpindexHTTPResponse {
        let request = try await libraryRequest(
            session: session, method: method, path: path, query: query, headers: headers, body: body
        )
        let response = try await transport.send(request.http)
        try await checkLibraryResponse(response, session: session, server: request.server)
        return response
    }

    func receiveLibraryFile(
        session: UUID, path: String, headers: [String: String], receive: @escaping ShpindexStreamReceiver
    ) async throws {
        let request = try await libraryRequest(
            session: session, method: "GET", path: path, query: [], headers: headers, body: nil
        )
        try await transport.receive(request.http, into: { event in
            try self.checkLibrarySession(session)
            if case .response(let response) = event {
                try await self.checkLibraryResponse(response, session: session, server: request.server)
            }
            try await receive(event)
        })
    }

    private func libraryRequest(
        session: UUID, method: String, path: String, query: [URLQueryItem],
        headers: [String: String], body: Data?
    ) async throws -> (http: ShpindexHTTPRequest, server: URL) {
        try checkLibrarySession(session)
        guard let account = libraryAccount else { throw ShpindexLibraryError.notSignedIn }
        if let deadline = serverRetryAfter[account.serverURL], clock.now < deadline {
            throw ShpindexAccountError.serverRetryPending
        }
        let stored = try await tokens.token(for: account.tokenKey)
        // The account may have changed while the Keychain was being read.
        try checkLibrarySession(session)
        guard let token = stored else {
            await markUnauthorized()
            throw ShpindexSyncError.unauthorized
        }
        let base = ShpindexAccountAPI.request(method, account.serverURL, path, token: token, body: body)
        guard var components = URLComponents(url: base.url, resolvingAgainstBaseURL: false) else {
            throw ShpindexSyncError.invalidHTTPResponse
        }
        if !query.isEmpty {
            components.queryItems = query
            // The server parses form-style query strings, where a bare plus is a space.
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else { throw ShpindexSyncError.invalidHTTPResponse }
        // Callers may override Accept/Content-Type, never Authorization.
        let extra = headers.filter { $0.key.caseInsensitiveCompare("Authorization") != .orderedSame }
        return (.init(method: base.method, url: url, headers: base.headers.merging(extra) { _, value in value },
                      body: body), account.serverURL)
    }

    private func checkLibraryResponse(_ response: ShpindexHTTPResponse, session: UUID, server: URL) async throws {
        try checkLibrarySession(session)
        if response.statusCode == 401 {
            await markUnauthorized()
            throw ShpindexSyncError.unauthorized
        }
        if response.statusCode == 429 || response.statusCode == 503 {
            recordServerRetry(response.failure(message: ""), server: server)
        }
    }

    private var api: ShpindexAccountAPI {
        ShpindexAccountAPI { request, server in try await self.send(request, server: server) }
    }

    @discardableResult
    private func recordServerRetry(_ error: Error, server: URL) -> Bool {
        guard case .retryAfter(_, let delay) = error as? ShpindexSyncError else { return false }
        serverRetryAfter[server] = clock.now.advanced(by: delay)
        return true
    }

    private func send(_ request: ShpindexHTTPRequest, server: URL) async throws -> Data {
        if let deadline = serverRetryAfter[server], clock.now < deadline {
            throw ShpindexAccountError.serverRetryPending
        }
        let response = try await transport.send(request)
        guard (200..<300).contains(response.statusCode) else {
            let error = response.failure(message: "")
            recordServerRetry(error, server: server)
            throw error
        }
        return response.body
    }
}

extension EnvironmentValues {
    @Entry var shpindexSync: ShpindexSyncCoordinator?
}
