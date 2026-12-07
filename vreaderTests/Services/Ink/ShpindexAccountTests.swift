import Foundation
import SwiftData
import Testing
@testable import vreader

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

    @Test func loginBodyEncodesDeviceID() async throws {
        let fixture = AccountFixture()
        await fixture.signIn()
        await fixture.coordinator.signOut()
        await fixture.signIn()

        let login = try #require(fixture.transport.requests.last { $0.url.path == "/v1/auth/login" })
        let body = try #require(login.body)
        let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let device = try #require(payload["device"] as? [String: Any])
        #expect((device["id"] as? String)?.lowercased() == "2d732d1f-14aa-49ce-a7cd-e541ed450358")
        #expect(device["device_id"] == nil)
        #expect(device["platform"] as? String == "ios")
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
            for: Schema(SchemaV12.models),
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

    @Test func networkFailureBacksOffBeforeAnotherTrigger() async {
        let fixture = AccountFixture(sync: { throw URLError(.notConnectedToInternet) })
        await fixture.signIn()
        await fixture.coordinator.requestSync()?.value
        #expect(fixture.coordinator.lastError == "Couldn’t reach the sync server. Try again later.")
        #expect(fixture.coordinator.requestSync() == nil)
        #expect(fixture.coordinator.lastSync == nil)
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
        sync: @escaping @MainActor () async throws -> Void = {}
    ) {
        coordinator = ShpindexSyncCoordinator(
            defaults: UserDefaults(suiteName: "ShpindexAccountTests.\(UUID())")!,
            tokens: tokens,
            transport: transport,
            makeSync: { _, _ in sync },
            delay: delay
        )
    }

    func signIn() async {
        await coordinator.signIn(server: "https://example.test/", username: "reader", password: "password")
    }
}

@MainActor
private final class AccountTransport: ShpindexHTTPTransport {
    var requests: [ShpindexHTTPRequest] = []
    var serverBody = #"{"name":"My Index","version":"1.0","api_versions":["v1"],"sync_protocol":1,"min_sync_protocol":1,"limits":{},"features":[]}"#
    var syncErrorCode = "invalid_token"
    var paths: [String] { requests.map(\.url.path) }

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        requests.append(request)
        let body: String
        switch request.url.path {
        case "/v1/server":
            body = serverBody
        case "/v1/auth/login":
            body = #"{"token":"secret-token","token_id":"c7633688-93de-41f6-a8dd-fbdbc94cd35e","device_id":"2d732d1f-14aa-49ce-a7cd-e541ed450358","user":{"id":"c809b3b2-637d-499b-aa53-fa9d61a11214","username":"reader"},"scopes":["sync"]}"#
        case "/v1/sync/changes":
            return .init(statusCode: 401, body: Data(#"{"error":"\#(syncErrorCode)"}"#.utf8))
        default:
            return .init(statusCode: 204)
        }
        return .init(statusCode: 200, body: Data(body.utf8))
    }
}

@MainActor
private final class MemoryTokens: ShpindexTokenStoring {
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
