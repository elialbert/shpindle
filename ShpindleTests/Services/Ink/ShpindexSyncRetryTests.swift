// Purpose: Task 0218 — when buffered sync work goes out after the server was
// unreachable: at launch (a new process over a store with pending ops), on return
// to the foreground, when the network path changes (Tailscale coming up), and on a
// backoff timer while the app is active (never in the background). Also the quiet
// Settings status line and the sync-failure log line.

import Foundation
import Testing
@testable import Shpindle

@MainActor
private final class RetryFixture {
    let sleeper = ManualSleeper()
    let coordinator: ShpindexSyncCoordinator
    var attempts = 0
    /// Attempts that throw (in order); later ones succeed.
    var failures: [any Error]
    var pending = 0

    init(failures: [any Error], jitter: Double = 1) {
        self.failures = failures
        var fixture: RetryFixture?
        coordinator = ShpindexSyncCoordinator(
            defaults: UserDefaults(suiteName: "ShpindexSyncRetryTests.\(UUID())")!,
            tokens: MemoryTokens(), transport: AccountTransport(),
            makeSync: { _, _ in {
                guard let fixture else { return }
                fixture.attempts += 1
                if !fixture.failures.isEmpty { throw fixture.failures.removeFirst() }
            } },
            delay: { _ in try await Task.sleep(for: .seconds(3600)) },
            jitter: { jitter },
            timerSleep: sleeper.sleep
        )
        fixture = self
        coordinator.countPending = { [weak self] in self?.pending ?? 0 }
    }

    func signIn() async {
        await coordinator.signIn(server: "https://example.test", username: "reader", password: "password")
    }

    /// The first sync fails offline; the coordinator is now backing off.
    func failOnce() async {
        await signIn()
        await coordinator.requestSync()?.value
        #expect(attempts == 1)
        #expect(coordinator.requestSync() == nil, "backing off")
    }
}

@Suite("Task 0218: retry triggers after Shpindex was unreachable")
@MainActor
struct ShpindexSyncRetryTests {

    // MARK: - Launch

    @Test("A relaunch after the app was killed with changes waiting sends them at launch")
    func launchFlushesChangesLeftByAKilledSession() async throws {
        let sha = String(repeating: "f", count: 64)
        let bookId = "6f1c2a8e-0b7d-4f43-9a51-3c0de2b1a219"
        let fingerprint = DocumentFingerprint(contentSHA256: sha, fileByteCount: 4096, format: .epub)
        let server = ShpindexAnnotationFakeServer()
        await server.addBook(id: bookId, sha: sha, fingerprint: fingerprint.canonicalKey)
        let transport = LaunchTransport(account: AccountTransport(), sync: server)
        transport.account.syncErrorCode = nil
        let store = try PersistenceTestHelper.makePersistence()
        _ = try await PersistenceTestHelper.insertBook(persistence: store, sha: sha, byteCount: 4096)
        let defaults = UserDefaults(suiteName: "ShpindexSyncRetryTests.launch.\(UUID())")!
        let tokens = MemoryTokens()

        // The first process signs in, then reads offline and is killed before any push.
        var first: ShpindexSyncCoordinator? = ShpindexSyncCoordinator(
            store: store, defaults: defaults, tokens: tokens, transport: transport
        )
        await first?.signIn(server: "https://example.test", username: "reader", password: "password")
        let key = try #require(first?.account?.tokenKey)
        first = nil    // killed: its position debounce never fires
        let json = """
        {"id":"\(bookId)","rev":1,"title":"Linked","authors":[],
         "file":{"sha256":"\(sha)","size":4096,"fingerprint":"\(fingerprint.canonicalKey)"}}
        """
        try await store.linkShpindexLibraryBook(
            try JSONDecoder().decode(ShpindexLibraryBook.self, from: Data(json.utf8)), fingerprint: fingerprint,
            accountKey: key
        )
        let legacy = Shpindle.Locator(
            bookFingerprint: fingerprint, href: "ch5.xhtml", progression: 0.55, totalProgression: 0.37,
            cfi: nil, page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil
        )
        try await store.saveShpindleLocator(
            bookFingerprintKey: fingerprint.canonicalKey,
            shpindleLocator: ShpindleLocator(
                fingerprintKey: fingerprint.canonicalKey, originalFormat: .epub, engine: .readium,
                readiumLocatorJSON: #"{"href":"ch5.xhtml","type":"application/xhtml+xml","locations":{"progression":0.55}}"#,
                legacyLocator: legacy
            ),
            legacyLocator: legacy, deviceId: "device-1"
        )

        // Relaunch: a new coordinator over the same store; the app's launch task syncs.
        let relaunched = ShpindexSyncCoordinator(store: store, defaults: defaults, tokens: tokens, transport: transport)
        await relaunched.refreshPendingChanges()
        #expect(relaunched.pendingChanges == 1)
        #expect(relaunched.pendingStatusText?.hasPrefix("1 change waiting to sync") == true)
        await relaunched.requestSync(reconcileLibrary: true)?.value
        let pushed = try JSONSerialization.jsonObject(with: Data(try await server.opsJSON(ofType: "position"))) as? [[String: Any]]
        #expect(pushed?.count == 1)
        #expect(relaunched.pendingChanges == 0)
        #expect(relaunched.pendingStatusText == nil)
    }

    // MARK: - Foreground

    @Test("Returning to the foreground retries at once, even while backing off")
    func foregroundRetriesDuringBackoff() async throws {
        let fixture = RetryFixture(failures: [URLError(.timedOut)])
        await fixture.failOnce()
        fixture.coordinator.appLeftForeground()
        let task = try #require(fixture.coordinator.appBecameActive())
        await task.value
        #expect(fixture.attempts == 2)
        #expect(fixture.coordinator.lastSync != nil)
        #expect(fixture.coordinator.lastError == nil)
    }

    // MARK: - Network path

    @Test("A network change after a failed sync retries once the path settles")
    func pathChangeRetriesAfterFailure() async throws {
        let fixture = RetryFixture(failures: [URLError(.cannotConnectToHost)])
        await fixture.failOnce()
        await fixture.sleeper.waitUntilRequested(count: 1)    // the backoff timer
        let task = try #require(fixture.coordinator.networkPathDidChange(satisfied: true))
        await fixture.sleeper.waitUntilRequested(count: 2)
        #expect(await fixture.sleeper.requested.last == ShpindexSyncCoordinator.networkChangeSettle)
        // The path change supersedes the backoff timer.
        while await fixture.sleeper.cancelledCount < 1 { await Task.yield() }
        await fixture.sleeper.waitUntilSleeping(count: 1)
        await fixture.sleeper.fireAll()
        await task.value
        #expect(fixture.attempts == 2)
        #expect(fixture.coordinator.lastSync != nil)
    }

    @Test("Several path changes in a burst make one retry")
    func pathChangeBurstRetriesOnce() async throws {
        let fixture = RetryFixture(failures: [URLError(.cannotConnectToHost)])
        await fixture.failOnce()
        await fixture.sleeper.waitUntilRequested(count: 1)
        fixture.coordinator.networkPathDidChange(satisfied: true)
        fixture.coordinator.networkPathDidChange(satisfied: true)
        let last = try #require(fixture.coordinator.networkPathDidChange(satisfied: true))
        // The backoff timer and the two earlier debounces are cancelled; the last one waits.
        while await fixture.sleeper.cancelledCount < 3 { await Task.yield() }
        await fixture.sleeper.waitUntilSleeping(count: 1)
        await fixture.sleeper.fireAll()
        await last.value
        #expect(fixture.attempts == 2)
    }

    @Test("A network change with nothing failed and nothing pending sends nothing")
    func pathChangeWhenHealthyDoesNothing() async throws {
        let fixture = RetryFixture(failures: [])
        await fixture.signIn()
        await fixture.coordinator.requestSync()?.value
        let task = try #require(fixture.coordinator.networkPathDidChange(satisfied: true))
        await fixture.sleeper.waitUntilSleeping(count: 1)
        await fixture.sleeper.fireAll()
        await task.value
        #expect(fixture.attempts == 1)
    }

    @Test("A network change with changes pending flushes them")
    func pathChangeFlushesPending() async throws {
        let fixture = RetryFixture(failures: [])
        await fixture.signIn()
        await fixture.coordinator.requestSync()?.value
        fixture.pending = 2
        let task = try #require(fixture.coordinator.networkPathDidChange(satisfied: true))
        await fixture.sleeper.waitUntilSleeping(count: 1)
        await fixture.sleeper.fireAll()
        await task.value
        #expect(fixture.attempts == 2)
    }

    @Test("Losing the network, or a change while in the background, sends nothing")
    func pathChangeIgnoredWhenOfflineOrBackground() async throws {
        let fixture = RetryFixture(failures: [URLError(.notConnectedToInternet)])
        await fixture.failOnce()
        #expect(fixture.coordinator.networkPathDidChange(satisfied: false) == nil)
        fixture.coordinator.appLeftForeground()
        #expect(fixture.coordinator.networkPathDidChange(satisfied: true) == nil)
        #expect(fixture.attempts == 1)
    }

    @Test("The network monitor reports changes, not the first path it sees")
    func monitorReportsChangesOnly() {
        var reports: [Bool] = []
        let monitor = ShpindexNetworkMonitor { reports.append($0) }
        let wifi = ShpindexNetworkMonitor.PathState(satisfied: true, interfaces: ["wifi:en0"])
        let wifiAndTunnel = ShpindexNetworkMonitor.PathState(satisfied: true, interfaces: ["wifi:en0", "other:utun3"])
        monitor.receive(wifi)
        #expect(reports.isEmpty)
        monitor.receive(wifi)
        #expect(reports.isEmpty)
        monitor.receive(wifiAndTunnel)      // Tailscale's tunnel came up
        #expect(reports == [true])
        monitor.receive(.init(satisfied: false, interfaces: []))
        #expect(reports == [true, false])
    }

    // MARK: - Backoff timer

    @Test("While active, a failed sync retries on a growing backoff, never in a tight loop")
    func backoffTimerRetriesWithGrowingDelay() async throws {
        let fixture = RetryFixture(failures: [URLError(.timedOut), URLError(.timedOut), URLError(.timedOut)])
        await fixture.failOnce()
        var delays: [Duration] = []
        for attempt in 2...4 {
            await fixture.sleeper.waitUntilSleeping(count: 1)
            delays.append(try #require(await fixture.sleeper.requested.last))
            await fixture.sleeper.fireAll()
            while fixture.attempts < attempt || fixture.coordinator.isSyncing { await Task.yield() }
        }
        #expect(fixture.attempts == 4)
        #expect(delays == [.seconds(10), .seconds(20), .seconds(40)])
        // The fourth attempt succeeded: no further timer.
        #expect(fixture.coordinator.lastSync != nil)
        #expect(await fixture.sleeper.pendingCount == 0)
    }

    @Test("The backoff never passes about five minutes")
    func backoffIsCapped() {
        #expect(ShpindexSyncCoordinator.networkBackoff(failures: 1) == 10)
        #expect(ShpindexSyncCoordinator.networkBackoff(failures: 6) == 320)
        #expect(ShpindexSyncCoordinator.networkBackoff(failures: 60) == 320)
    }

    @Test("Going to the background cancels the backoff timer")
    func backgroundCancelsTimer() async throws {
        let fixture = RetryFixture(failures: [URLError(.timedOut)])
        await fixture.failOnce()
        await fixture.sleeper.waitUntilSleeping(count: 1)
        fixture.coordinator.appLeftForeground()
        while await fixture.sleeper.cancelledCount < 1 { await Task.yield() }
        await fixture.sleeper.fireAll()
        #expect(fixture.attempts == 1)
    }

    @Test("A failure while in the background arms no timer")
    func backgroundFailureArmsNoTimer() async throws {
        let fixture = RetryFixture(failures: [URLError(.timedOut)])
        await fixture.signIn()
        fixture.coordinator.appLeftForeground()
        await fixture.coordinator.requestSync()?.value
        #expect(fixture.attempts == 1)
        #expect(await fixture.sleeper.requested.isEmpty)
    }

    @Test("Signing out cancels the timers")
    func signOutCancelsTimers() async throws {
        let fixture = RetryFixture(failures: [URLError(.timedOut)])
        await fixture.failOnce()
        await fixture.sleeper.waitUntilSleeping(count: 1)
        await fixture.coordinator.signOut()
        while await fixture.sleeper.cancelledCount < 1 { await Task.yield() }
        #expect(fixture.coordinator.pendingChanges == 0)
        #expect(fixture.coordinator.networkPathDidChange(satisfied: true) == nil)
    }

    // MARK: - Status line

    @Test("The status line counts waiting changes and says when the last sync was")
    func statusLineText() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(ShpindexSyncCoordinator.pendingStatusText(pending: 0, lastSync: now, now: now) == nil)
        let one = ShpindexSyncCoordinator.pendingStatusText(pending: 1, lastSync: nil, now: now)
        #expect(one == "1 change waiting to sync · not synced yet")
        let many = try? #require(ShpindexSyncCoordinator.pendingStatusText(
            pending: 3, lastSync: now.addingTimeInterval(-2 * 86_400), now: now
        ))
        #expect(many?.hasPrefix("3 changes waiting to sync · last synced ") == true)
        #expect(many?.contains("2 days ago") == true)
    }

    @Test("A failed sync refreshes the waiting count")
    func failureRefreshesPendingCount() async {
        let fixture = RetryFixture(failures: [URLError(.timedOut)])
        fixture.pending = 4
        await fixture.failOnce()
        #expect(fixture.coordinator.pendingChanges == 4)
        #expect(fixture.coordinator.pendingStatusText?.hasPrefix("4 changes waiting to sync") == true)
        fixture.pending = 0
        await fixture.coordinator.appBecameActive()?.value
        #expect(fixture.coordinator.pendingChanges == 0)
        #expect(fixture.coordinator.pendingStatusText == nil)
    }

    // MARK: - Diagnostics line

    @Test("The failure log line names the reason and the waiting count, never server text")
    func failureLogLine() {
        let line = ShpindexSyncCoordinator.failureLogLine(
            error: URLError(.timedOut), pending: 7, failures: 2, retryIn: 20, failingSince: Date(timeIntervalSince1970: 0)
        )
        #expect(line.contains("network(timedOut)"))
        #expect(line.contains("pending 7"))
        #expect(line.contains("failures 2"))
        #expect(line.contains("retry in 20s"))
        let server = ShpindexSyncCoordinator.failureLogLine(
            error: ShpindexSyncError.httpError(statusCode: 502, message: "SECRET"), pending: 0, failures: 1,
            retryIn: 10, failingSince: Date()
        )
        #expect(!server.contains("SECRET"))
    }
}

/// Account requests go to `AccountTransport`, sync requests to the fake sync server.
@MainActor
private final class LaunchTransport: ShpindexHTTPTransport {
    let account: AccountTransport
    let sync: ShpindexAnnotationFakeServer

    init(account: AccountTransport, sync: ShpindexAnnotationFakeServer) {
        self.account = account
        self.sync = sync
    }

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        if request.url.path.hasPrefix("/v1/sync/") || request.url.path.hasPrefix("/v1/team/") {
            return try await sync.handle(request, device: "phone")
        }
        return try await account.send(request)
    }
}
