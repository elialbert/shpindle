import Foundation
import SwiftData
import Testing
import UIKit
@testable import Shpindle

@MainActor
struct ShpindexAccountTests {
    @Test func loginPersistsTokenAndLogoutDeletesToken() async {
        let fixture = AccountFixture()
        await fixture.signIn()
        #expect(fixture.coordinator.serverName == "My Index")
        #expect(fixture.coordinator.account?.username == "reader")
        #expect(fixture.coordinator.account?.userID == "c809b3b2-637d-499b-aa53-fa9d61a11214")
        #expect(fixture.tokens.values.values.first == "secret-token")
        #expect(fixture.transport.paths.prefix(2) == ["/v1/server", "/v1/auth/login"])

        await fixture.coordinator.signOut()
        #expect(fixture.coordinator.account == nil)
        #expect(fixture.tokens.values.isEmpty)
        #expect(fixture.transport.paths.last == "/v1/auth/logout")
    }

    @Test func signOutWithTheServerUnreachableLeavesNoErrorUnderTheSignInForm() async {
        let fixture = AccountFixture()
        await fixture.signIn()
        fixture.transport.logoutFails = true

        await fixture.coordinator.signOut()

        #expect(fixture.coordinator.account == nil)
        #expect(fixture.tokens.values.isEmpty)
        #expect(fixture.coordinator.lastError == nil)
    }

    @Test func loginBodyEncodesEveryField() async throws {
        let fixture = AccountFixture()
        await fixture.signIn()
        await fixture.coordinator.signOut()
        fixture.transport.newDeviceID = UUID().uuidString
        await fixture.coordinator.signIn(server: "https://example.test", username: "Reader Alias", password: "password")

        let login = try #require(fixture.transport.requests.last { $0.url.path == "/v1/auth/login" })
        let body = try #require(login.body)
        let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let device = try #require(payload["device"] as? [String: Any])
        #expect((device["id"] as? String)?.lowercased() == "2d732d1f-14aa-49ce-a7cd-e541ed450358")
        #expect(Set(payload.keys) == ["username", "password", "device"])
        #expect(payload["username"] as? String == "Reader Alias")
        #expect(payload["password"] as? String == "password")
        #expect(Set(device.keys) == ["id", "platform", "name", "client_version"])
        let name = String(UIDevice.current.name.unicodeScalars.prefix(255))
        #expect(device["name"] as? String == (name.isEmpty ? "iOS device" : name))
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        #expect(device["client_version"] as? String == version)
        #expect(device["platform"] as? String == "ios")
    }

    @Test func reusedDeviceDeletesProvisionalDeviceWithItsToken() async throws {
        let fixture = AccountFixture()
        await fixture.signIn()
        let savedDevice = fixture.coordinator.account?.deviceID
        await fixture.coordinator.signOut()
        fixture.transport.newDeviceID = UUID().uuidString
        fixture.transport.token = "provisional-token"
        fixture.transport.reusedToken = "retained-token"

        await fixture.signIn()

        let deletion = try #require(fixture.transport.requests.last)
        #expect(deletion.method == "DELETE")
        #expect(deletion.url.path.lowercased() == "/v1/devices/\(fixture.transport.newDeviceID.lowercased())")
        #expect(deletion.headers["Authorization"] == "Bearer provisional-token")
        #expect(fixture.coordinator.account?.deviceID == savedDevice)
        #expect(fixture.tokens.values.values.first == "retained-token")
    }

    @Test(arguments: [
        #"{"name":"My Index","version":"1.0","api_versions":["v1"],"sync_protocol":2,"min_sync_protocol":1,"limits":{},"features":[]}"#,
        #"{"name":"My Index","version":"1.0","api_versions":["v1"],"sync_protocol":2,"limits":{},"features":[]}"#
    ])
    func compatibleProtocolAllowsLogin(serverBody: String) async {
        let fixture = AccountFixture()
        fixture.transport.serverBody = serverBody
        await fixture.signIn()
        #expect(fixture.coordinator.account != nil)
    }

    @Test(arguments: [
        #"{"name":"My Index","version":"1.0","api_versions":["v1"],"sync_protocol":2,"min_sync_protocol":2,"limits":{},"features":[]}"#,
        #"{"name":"My Index","version":"1.0","api_versions":["v1"],"sync_protocol":0,"min_sync_protocol":0,"limits":{},"features":[]}"#
    ])
    func incompatibleProtocolStopsBeforeLogin(serverBody: String) async {
        let fixture = AccountFixture()
        fixture.transport.serverBody = serverBody
        await fixture.signIn()
        #expect(fixture.coordinator.serverName == "My Index")
        #expect(fixture.coordinator.lastError?.contains("protocol") == true)
        #expect(fixture.transport.paths == ["/v1/server"])
        #expect(fixture.tokens.values.isEmpty)
    }

    @Test(arguments: ["invalid_token", "token_revoked"])
    func unauthorizedClearsTokenAndStopsSync(errorCode: String) async throws {
        let container = try ModelContainer(
            for: Schema(SchemaV18.models),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        let transport = AccountTransport()
        transport.syncErrorCode = errorCode
        let tokens = MemoryTokens()
        let defaults = UserDefaults(suiteName: "ShpindexAccountTests.\(UUID())")!
        let coordinator = ShpindexSyncCoordinator(
            store: PersistenceActor(modelContainer: container),
            defaults: defaults, tokens: tokens, transport: transport
        )
        await coordinator.signIn(server: "https://example.test", username: "reader", password: "password")
        await coordinator.requestSync()?.value
        #expect(coordinator.requiresSignIn)
        #expect(coordinator.lastError == ShpindexSyncCoordinator.reLoginMessage)
        #expect(tokens.values.isEmpty)
        #expect(coordinator.requestSync() == nil)
        #expect(coordinator.localInkDidChange() == nil)
        #expect(transport.paths == ["/v1/server", "/v1/auth/login", "/v1/sync/changes"])
        #expect(transport.requests.last?.headers["Authorization"] == "Bearer secret-token")
    }

    @Test func settingsRowAsksForSignInUntilSignedIn() async throws {
        let container = try ModelContainer(
            for: Schema(SchemaV18.models),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        let coordinator = ShpindexSyncCoordinator(
            store: PersistenceActor(modelContainer: container),
            defaults: UserDefaults(suiteName: "ShpindexAccountTests.\(UUID())")!,
            tokens: MemoryTokens(), transport: AccountTransport()
        )
        #expect(coordinator.settingsRowTitle == "Sign in to Shpindex")
        await coordinator.signIn(server: "https://example.test", username: "reader", password: "password")
        #expect(coordinator.settingsRowTitle == "Shpindex Account")
    }

    @Test func firstSignInAdoptsUnsyncedInk() async throws {
        let container = try ModelContainer(
            for: Schema(SchemaV18.models),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        let store = PersistenceActor(modelContainer: container)
        let transport = AccountTransport()
        let coordinator = ShpindexSyncCoordinator(
            store: store, defaults: UserDefaults(suiteName: "ShpindexAccountTests.\(UUID())")!,
            tokens: MemoryTokens(), transport: transport
        )
        let ink = InkAnnotationRecord(
            id: UUID(), bookId: "old-book", bookFingerprintKey: "local-book",
            fileSha256: String(repeating: "a", count: 64),
            locator: try InkAnchorBuilder.makeAnchor(href: "chapter.xhtml", progression: 0),
            color: "yellow", opacity: 0.35, width: 0.03,
            strokes: [try InkStroke(flatCoordinates: [1200, 3400, 2400, 3420])],
            layout: try InkLayout(aspectRatio: 0.65, fontSize: 18),
            clientData: nil, rev: 0, deleted: false,
            clientCreatedAt: Date(), createdAt: Date(), updatedAt: Date()
        )
        let op = try await store.saveLocalInkUpsert(ink)

        await coordinator.signIn(server: "https://example.test", username: "reader", password: "password")

        #expect(coordinator.account != nil)
        #expect(!coordinator.needsInkResetConfirmation)
        #expect(try await store.fetchPendingInkOutboxOps().map(\.opId) == [op.opId])
    }

    @Test func resetConfirmationIsHiddenWhileResetRuns() async {
        let gate = SyncGate()
        let coordinator = ShpindexSyncCoordinator(
            defaults: UserDefaults(suiteName: "ShpindexAccountTests.\(UUID())")!,
            tokens: MemoryTokens(), transport: AccountTransport(), makeSync: { _, _ in {} },
            prepareAccount: { _, reset in
                guard reset else { return false }
                await gate.run()
                return true
            }
        )
        await coordinator.signIn(server: "https://example.test", username: "reader", password: "password")
        #expect(coordinator.needsInkResetConfirmation)

        let reset = Task { await coordinator.confirmInkReset() }
        await gate.started()
        #expect(!coordinator.needsInkResetConfirmation)
        gate.release()
        await reset.value
        #expect(coordinator.account != nil)
    }

    @Test(arguments: [false, true])
    func switchingAccountsRequiresResetBeforeSync(changeServer: Bool) async throws {
        let container = try ModelContainer(
            for: Schema(SchemaV18.models),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        let store = PersistenceActor(modelContainer: container)
        let transport = AccountTransport()
        let coordinator = ShpindexSyncCoordinator(
            store: store, defaults: UserDefaults(suiteName: "ShpindexAccountTests.\(UUID())")!,
            tokens: MemoryTokens(), transport: transport
        )
        let ink = InkAnnotationRecord(
            id: UUID(), bookId: "old-book", bookFingerprintKey: "local-book",
            fileSha256: String(repeating: "a", count: 64),
            locator: try InkAnchorBuilder.makeAnchor(href: "chapter.xhtml", progression: 0),
            color: "yellow", opacity: 0.35, width: 0.03,
            strokes: [try InkStroke(flatCoordinates: [1200, 3400, 2400, 3420])],
            layout: try InkLayout(aspectRatio: 0.65, fontSize: 18),
            clientData: nil, rev: 42, deleted: false,
            clientCreatedAt: Date(), createdAt: Date(), updatedAt: Date()
        )
        let local = InkAnnotationRecord(
            id: UUID(), bookId: ink.bookFingerprintKey, bookFingerprintKey: ink.bookFingerprintKey,
            fileSha256: ink.fileSha256, locator: ink.locator, color: ink.color,
            opacity: ink.opacity, width: ink.width, strokes: ink.strokes, layout: ink.layout,
            clientData: nil, rev: 0, deleted: false,
            clientCreatedAt: Date(), createdAt: Date(), updatedAt: Date()
        )
        await coordinator.signIn(server: "https://example.test", username: "reader", password: "password")
        let localOp = try await store.saveLocalInkUpsert(local)
        try await store.applyIncrementalSyncPull(.init(
            books: [], inkUpserts: [ink], annotationTombstones: [],
            cursor: "old-cursor", epoch: "old-epoch", tenantId: "old-tenant", headRev: 42
        ))
        try await store.replaceTeammateInkSnapshot(records: [
            TeammateInkAnnotationRecord(
                userId: "teammate", annotationId: UUID(), bookId: ink.bookId,
                bookFingerprintKey: ink.bookFingerprintKey, fileSha256: ink.fileSha256,
                locator: ink.locator, color: ink.color, opacity: ink.opacity, width: ink.width,
                strokes: ink.strokes, layout: ink.layout, rev: 42,
                clientCreatedAt: nil, createdAt: nil, updatedAt: nil
            )
        ], cursor: "old-team-cursor", headRev: 42)
        let oldOp = try await store.saveLocalInkUpsert(ink)
        await coordinator.signOut()
        let newServer = changeServer ? "https://another.test" : "https://example.test"
        if !changeServer { transport.userID = UUID().uuidString }
        transport.username = "new-reader"
        transport.token = "new-token"
        transport.newDeviceID = UUID().uuidString
        transport.syncErrorCode = nil
        let requestCount = transport.requests.count
        await coordinator.signIn(server: newServer, username: "reader", password: "password")
        #expect(transport.paths.dropFirst(requestCount) == ["/v1/server", "/v1/auth/login"])
        #expect(coordinator.needsInkResetConfirmation)
        #expect(coordinator.inkResetMessage.contains("reader @ https://example.test"))
        #expect(coordinator.inkResetMessage.contains("upload to new-reader"))
        let pathsBeforeSync = transport.paths
        #expect(coordinator.requestSync(manual: true) == nil)
        #expect(coordinator.localInkDidChange() == nil)
        #expect(transport.paths == pathsBeforeSync)
        #expect(try await store.fetchPendingInkOutboxOps().map(\.opId) == [localOp.opId, oldOp.opId])

        await coordinator.cancelInkReset()
        #expect(coordinator.requestSync() == nil)
        await coordinator.signIn(server: newServer, username: "reader", password: "password")
        await coordinator.confirmInkReset()
        let cleared = try await store.fetchInkSyncState()
        #expect(cleared.syncCursor == nil)
        #expect(cleared.syncEpoch == nil)
        #expect(cleared.tenantId == nil)
        #expect(try await store.fetchAllTeammateInkAnnotations().isEmpty)
        await coordinator.requestSync()?.value
        let pull = try #require(transport.requests.first { $0.url.path == "/v1/sync/changes" })
        #expect(URLComponents(url: pull.url, resolvingAgainstBaseURL: false)?.queryItems?.contains {
            $0.name == "cursor"
        } == false)
        let push = try #require(transport.requests.first { $0.url.path == "/v1/sync/push" })
        #expect(pull.headers["Authorization"] == "Bearer new-token")
        #expect(push.headers["Authorization"] == "Bearer new-token")
        let body = try #require(push.body)
        let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(payload["epoch"] as? String == "new-epoch")
        let ops = try #require(payload["ops"] as? [[String: Any]])
        #expect(ops.count == 1)
        let op = try #require(ops.first)
        #expect((op["id"] as? String)?.lowercased() == local.id.uuidString.lowercased())
        #expect(op["base_rev"] as? Int == 0)
        #expect((op["op_id"] as? String)?.lowercased() != localOp.opId.uuidString.lowercased())
        #expect(try await store.fetchInkAnnotation(id: ink.id) == nil)
        #expect(try await store.fetchInkAnnotation(id: local.id)?.strokes == local.strokes)
    }

    @Test func manualSyncBypassesNetworkBackoffAndShowsResult() async throws {
        var attempts = 0
        let fixture = AccountFixture(sync: {
            attempts += 1
            if attempts == 1 { throw URLError(.notConnectedToInternet) }
        })
        await fixture.signIn()
        await fixture.coordinator.requestSync()?.value
        #expect(fixture.coordinator.requestSync() == nil)
        let retry = try #require(fixture.coordinator.requestSync(manual: true))
        await retry.value
        #expect(attempts == 2)
        #expect(fixture.coordinator.lastError == nil)
        #expect(fixture.coordinator.lastSync != nil)
    }

    @Test(arguments: [429, 503])
    func retryAfterBlocksManualAndAutomaticRequests(status: Int) async {
        let fixture = AccountFixture(sync: {
            throw ShpindexHTTPResponse(statusCode: status, headers: ["retry-after": "120"])
                .failure(message: "")
        })
        await fixture.signIn()
        await fixture.coordinator.requestSync()?.value
        #expect(fixture.coordinator.requestSync() == nil)
        #expect(fixture.coordinator.requestSync(manual: true) == nil)
        #expect(fixture.coordinator.lastError == ShpindexAccountError.serverRetryPending.userMessage)
    }

    @Test func retryAfterAcceptsHTTPDate() {
        let response = ShpindexHTTPResponse(
            statusCode: 503, headers: ["Retry-After": "Thu, 01 Jan 1970 00:02:00 GMT"]
        )
        #expect(response.failure(message: "", now: Date(timeIntervalSince1970: 0)) ==
            .retryAfter(statusCode: 503, delay: .seconds(120)))
    }

    @Test func networkFailureBacksOffBeforeAnotherTrigger() async {
        let fixture = AccountFixture(sync: { throw URLError(.notConnectedToInternet) })
        await fixture.signIn()
        await fixture.coordinator.requestSync()?.value
        #expect(fixture.coordinator.lastError == "Couldn’t reach the sync server. Try again later.")
        #expect(fixture.coordinator.requestSync() == nil)
        #expect(fixture.coordinator.lastSync == nil)
    }

    @Test func networkBackoffIsScaledByJitter() async {
        // Zero jitter collapses the wait, so the next automatic trigger runs.
        let fixture = AccountFixture(jitter: { 0 }, sync: { throw URLError(.notConnectedToInternet) })
        await fixture.signIn()
        await fixture.coordinator.requestSync()?.value
        let retry = fixture.coordinator.requestSync()
        #expect(retry != nil)
        await retry?.value
    }

    @Test(.timeLimit(.minutes(1))) func concurrentTriggersRunOneFollowUp() async throws {
        let gate = SyncGate()
        let fixture = AccountFixture(sync: { await gate.run() })
        await fixture.signIn()
        let cycle = try #require(fixture.coordinator.requestSync())
        await gate.started()
        fixture.coordinator.requestSync()
        fixture.coordinator.requestSync()
        gate.release()
        await gate.started()
        gate.release()
        await cycle.value
        #expect(gate.calls == 2)
    }

    @Test(.timeLimit(.minutes(1))) func signInAfterRejectionDoesNotLoseItsSyncToTheCancelledCycle() async throws {
        let gate = SyncGate()
        var syncs = 0
        // Only the first sync is held; like a slow request, it outlives its cancellation.
        let fixture = AccountFixture(sync: {
            syncs += 1
            if syncs == 1 { await gate.run() }
        })
        await fixture.signIn()
        fixture.coordinator.requestSync()
        await gate.started()
        fixture.transport.library = { _ in .init(statusCode: 401) }
        await #expect(throws: ShpindexSyncError.unauthorized) {
            _ = try await fixture.coordinator.readLibrary(
                session: fixture.coordinator.librarySession, path: "/v1/books"
            )
        }

        // As ShpindexAccountView does: sign in, then ask for a sync.
        let relogin = Task {
            await fixture.signIn()
            return fixture.coordinator.requestSync()
        }
        // Lets sign-in get as far as it can while the old cycle is still running.
        for _ in 0..<1_000 { await Task.yield() }
        gate.release()
        let next = await relogin.value
        await next?.value

        #expect(syncs == 2)
    }

    @Test(.timeLimit(.minutes(1))) func repeatedEditsDebounceAndSignedOutMakesNoRequests() async throws {
        let timer = SyncGate()
        let sync = SyncGate()
        let fixture = AccountFixture(delay: { _ in await timer.run() }, sync: { await sync.run() })
        #expect(fixture.coordinator.localInkDidChange() == nil)
        #expect(fixture.coordinator.requestSync() == nil)
        #expect(fixture.transport.paths.isEmpty)
        await fixture.signIn()

        let first = try #require(fixture.coordinator.localInkDidChange())
        await timer.started()
        let second = try #require(fixture.coordinator.localInkDidChange())
        timer.release()
        await first.value
        await timer.started()
        #expect(sync.calls == 0)
        timer.release()
        await sync.started()
        sync.release()
        await second.value
        #expect(sync.calls == 1)
    }
}

@MainActor
private final class AccountFixture {
    let transport = AccountTransport()
    let tokens = MemoryTokens()
    let coordinator: ShpindexSyncCoordinator

    init(
        delay: @escaping ShpindexSyncCoordinator.Delay = { try await Task.sleep(for: $0) },
        jitter: @escaping () -> Double = { 1 },
        sync: @escaping @MainActor () async throws -> Void = {}
    ) {
        coordinator = ShpindexSyncCoordinator(
            defaults: UserDefaults(suiteName: "ShpindexAccountTests.\(UUID())")!,
            tokens: tokens,
            transport: transport,
            makeSync: { _, _ in sync },
            delay: delay,
            jitter: jitter
        )
    }

    func signIn() async {
        await coordinator.signIn(server: "https://example.test/", username: "reader", password: "password")
    }
}

@MainActor
final class AccountTransport: ShpindexHTTPTransport {
    var requests: [ShpindexHTTPRequest] = []
    var library: ((ShpindexHTTPRequest) throws -> ShpindexHTTPResponse)?
    var stream: ((ShpindexHTTPRequest, ShpindexStreamReceiver) async throws -> Void)?
    var serverBody = #"{"name":"My Index","version":"1.0","api_versions":["v1"],"sync_protocol":1,"min_sync_protocol":1,"limits":{},"features":[]}"#
    var syncErrorCode: String? = "invalid_token"
    var token = "secret-token"
    var reusedToken: String?
    /// Makes the logout request fail like an unreachable server.
    var logoutFails = false
    var newDeviceID = "2d732d1f-14aa-49ce-a7cd-e541ed450358"
    var username = "reader"
    var userID = "c809b3b2-637d-499b-aa53-fa9d61a11214"
    var paths: [String] { requests.map(\.url.path) }

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        requests.append(request)
        if logoutFails, request.url.path == "/v1/auth/logout" { throw URLError(.notConnectedToInternet) }
        if request.url.path.hasPrefix("/v1/books"), let library { return try library(request) }
        let body: String
        switch request.url.path {
        case "/v1/server":
            body = serverBody
        case "/v1/auth/login":
            let payload = try request.body.map { try JSONSerialization.jsonObject(with: $0) }
            let device = (payload as? [String: Any])?["device"] as? [String: Any]
            let deviceID = device?["id"] as? String ?? newDeviceID
            let token = device?["id"] is String ? reusedToken ?? token : token
            body = #"{"token":"\#(token)","token_id":"c7633688-93de-41f6-a8dd-fbdbc94cd35e","device_id":"\#(deviceID)","user":{"id":"\#(userID)","username":"\#(username)"},"scopes":["sync"]}"#
        case "/v1/sync/changes":
            if let syncErrorCode {
                return .init(statusCode: 401, body: Data(#"{"code":"\#(syncErrorCode)"}"#.utf8))
            }
            body = #"{"changes":[],"cursor":"new-cursor","epoch":"new-epoch","tenant_id":"new-tenant","has_more":false,"head_rev":1}"#
        case "/v1/sync/push":
            body = #"{"results":[],"head_rev":1}"#
        case "/v1/team/changes":
            body = #"{"changes":[],"cursor":"new-team-cursor","has_more":false,"head_rev":1}"#
        default:
            return .init(statusCode: 204)
        }
        return .init(statusCode: 200, body: Data(body.utf8))
    }
    func receive(_ request: ShpindexHTTPRequest, into receive: @escaping ShpindexStreamReceiver) async throws {
        if let stream {
            requests.append(request)
            try await stream(request, receive)
        } else {
            let response = try await send(request)
            try await receive(.response(response))
            try await receive(.bytes(response.body))
        }
    }
}

@MainActor
final class MemoryTokens: ShpindexTokenStoring {
    var values: [String: String] = [:]
    func token(for key: String) throws -> String? { values[key] }
    func save(_ token: String, for key: String) throws { values[key] = token }
    func delete(for key: String) throws { values.removeValue(forKey: key) }
}

@MainActor
private final class SyncGate {
    private(set) var calls = 0
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var running: CheckedContinuation<Void, Never>?

    func run() async {
        calls += 1
        await withCheckedContinuation {
            running = $0
            startWaiter?.resume()
            startWaiter = nil
        }
    }

    func started() async {
        if running != nil { return }
        await withCheckedContinuation { startWaiter = $0 }
    }

    func release() {
        running?.resume()
        running = nil
    }
}
