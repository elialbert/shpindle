// Purpose: Task 0111 — preference sync against a real Shpindex (the dev server).
// Runs only when the test runner gets credentials through the environment
// (TEST_RUNNER_SHPINDEX_URL, TEST_RUNNER_E2E_A_TOKEN, TEST_RUNNER_E2E_A_USER,
// TEST_RUNNER_E2E_A_PASSWORD, TEST_RUNNER_E2E_B_TOKEN); CI has none and skips.
// Never put credentials in the repo.
//
// Scenarios: E1 phone → tablet round trip (first-use GET, staging, device-type
// scoping, feed row); E2 409 conflict between two devices of one user; E3
// never-synced keys; E4 preferences are per user.

import Foundation
import Testing
@testable import Shpindle

private enum E2EEnv {
    static let env = ProcessInfo.processInfo.environment
    static var url: URL? { env["SHPINDEX_URL"].flatMap(URL.init(string:)) }
    static var aToken: String? { env["E2E_A_TOKEN"] }
    static var aUser: String? { env["E2E_A_USER"] }
    static var aPassword: String? { env["E2E_A_PASSWORD"] }
    static var bToken: String? { env["E2E_B_TOKEN"] }
    static var available: Bool {
        url != nil && [aToken, aUser, aPassword, bToken].allSatisfy { !($0 ?? "").isEmpty }
    }
}

/// Records request bodies so a test can check what left the device.
private actor RecordingTransport: ShpindexHTTPTransport {
    private let inner = URLSessionShpindexTransport()
    private(set) var bodies: [String] = []

    func send(_ request: ShpindexHTTPRequest) async throws -> ShpindexHTTPResponse {
        if let body = request.body { bodies.append(String(decoding: body, as: UTF8.self)) }
        return try await inner.send(request)
    }
}

@MainActor
private final class E2EDevice {
    let defaults: UserDefaults
    let engine: ShpindexPrefsSync
    let http: ShpindexPrefsHTTP
    let transport: RecordingTransport

    init(server: URL, token: String, deviceType: ShpindexPrefDeviceType, account: String) {
        defaults = UserDefaults(suiteName: "ShpindexPrefsE2E.\(UUID().uuidString)")!
        transport = RecordingTransport()
        http = ShpindexPrefsHTTP(baseURL: server, token: token, transport: transport)
        engine = ShpindexPrefsSync(prefsDefaults: defaults, stateDefaults: defaults, deviceType: deviceType,
                                   isBookOpen: { false }, observeDefaults: false)
        engine.accountDidSignIn(account)
    }

    func edit(_ key: String, _ value: ShpindexJSONValue) {
        ShpindexPrefCatalog.descriptor(for: key)!.write(value, defaults)
        engine.localDefaultsDidChange()
    }

    func local(_ key: String) -> ShpindexJSONValue { ShpindexPrefCatalog.descriptor(for: key)!.read(defaults) }

    func sync() async throws { try await engine.syncBeforePull(http) }

    /// Pulls the own feed (all pages) and hands the pref rows to the engine.
    func pullFeed() async throws -> [ShpindexPulledPref] {
        var cursor: String?
        var all: [ShpindexPulledPref] = []
        for _ in 0..<200 {
            var path = "/v1/sync/changes?limit=1000"
            if let cursor { path += "&cursor=\(cursor.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? cursor)" }
            let response = try await raw(http, "GET", path)
            #expect(response.statusCode == 200)
            let page = try JSONDecoder().decode(ShpindexSyncChangesResponse.self, from: response.body)
            let rows = page.changes.compactMap { $0.toPulledPref() }
            engine.receiveFeed(rows, epoch: page.epoch)
            all += rows
            cursor = page.cursor
            if !page.hasMore { break }
        }
        return all
    }
}

/// A request with a query string (ShpindexPrefsHTTP only takes a path).
private func raw(_ http: ShpindexPrefsHTTP, _ method: String, _ pathAndQuery: String, body: Data? = nil) async throws -> ShpindexHTTPResponse {
    let url = URL(string: http.baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + pathAndQuery)!
    var headers = ["Authorization": "Bearer \(http.token)", "Accept": "application/json"]
    if body != nil { headers["Content-Type"] = "application/json" }
    return try await http.transport.send(ShpindexHTTPRequest(method: method, url: url, headers: headers, body: body))
}

private func serverPrefs(_ http: ShpindexPrefsHTTP) async throws -> [ShpindexPulledPref] {
    let response = try await http.send("GET", "/v1/prefs")
    #expect(response.statusCode == 200)
    return try JSONDecoder().decode(ShpindexPrefsGetResponse.self, from: response.body).prefs.items
}

private func value(_ rows: [ShpindexPulledPref], _ key: String, _ scope: String = "global") -> ShpindexJSONValue? {
    rows.first { $0.key == key && $0.scope == scope && !$0.deleted }?.value
}

/// A second device for user A for this run, revoked afterwards.
private struct TempDevice {
    let token: String
    let deviceId: String

    static func login(server: URL, user: String, password: String) async throws -> TempDevice {
        let body = try JSONSerialization.data(withJSONObject: [
            "username": user, "password": password,
            "device": ["id": NSNull(), "name": "shpindle-0111 e2e tablet", "platform": "ios", "client_version": "e2e"],
        ])
        let url = server.appendingPathComponent("v1/auth/login")
        let response = try await URLSessionShpindexTransport().send(ShpindexHTTPRequest(
            method: "POST", url: url, headers: ["Content-Type": "application/json", "Accept": "application/json"], body: body
        ))
        try #require(response.statusCode == 200, "login status \(response.statusCode)")
        let object = try #require(try JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        return TempDevice(token: try #require(object["token"] as? String),
                          deviceId: try #require(object["device_id"] as? String))
    }

    func revoke(server: URL) async {
        let http = ShpindexPrefsHTTP(baseURL: server, token: token, transport: URLSessionShpindexTransport())
        _ = try? await http.send("DELETE", "/v1/devices/\(deviceId)")
    }
}

/// Deletes the entries these tests write, so every run starts from the same state.
private func resetKeys(_ http: ShpindexPrefsHTTP) async throws {
    let changes: [[String: Any]] = [
        ["key": "reader.theme", "scope": "global", "value": NSNull()],
        ["key": "reader.show_clock", "scope": "global", "value": NSNull()],
        ["key": "reader.font_size", "scope": "device_type:phone", "value": NSNull()],
        ["key": "reader.font_size", "scope": "device_type:tablet", "value": NSNull()],
    ]
    let response = try await http.send("PATCH", "/v1/prefs", body: try JSONSerialization.data(withJSONObject: ["changes": changes]))
    #expect(response.statusCode == 200, "reset status \(response.statusCode)")
}

@Suite("Prefs sync — e2e against dev Shpindex", .serialized, .enabled(if: E2EEnv.available, "needs e2e credentials in the environment"))
@MainActor
struct ShpindexPrefsE2ETests {
    let server = E2EEnv.url ?? URL(string: "https://invalid.test")!

    @Test("E1: phone change reaches a new tablet; size stays per device type; feed carries pref rows")
    func phoneToTabletRoundTrip() async throws {
        let phone = E2EDevice(server: server, token: E2EEnv.aToken!, deviceType: .phone, account: "e2e-a")
        try await resetKeys(phone.http)
        let info = try await phone.http.send("GET", "/v1/server")
        #expect(String(decoding: info.body, as: UTF8.self).contains("\"prefs\""), "server advertises prefs")

        try await phone.sync()
        phone.edit("reader.theme", .string("sepia"))
        phone.edit("reader.font_size", .int(25))
        phone.edit("reader.show_clock", .bool(false))
        try await phone.sync()
        #expect(phone.engine.state.pendingChanges().isEmpty)

        let stored = try await serverPrefs(phone.http)
        #expect(value(stored, "reader.theme") == .string("sepia"))
        #expect(value(stored, "reader.font_size", "device_type:phone") == .int(25))
        #expect(value(stored, "reader.show_clock") == .bool(false))

        let tablet = try await TempDevice.login(server: server, user: E2EEnv.aUser!, password: E2EEnv.aPassword!)
        defer { Task { await tablet.revoke(server: server) } }  // also on a throw
        let ipad = E2EDevice(server: server, token: tablet.token, deviceType: .tablet, account: "e2e-a")
        try await ipad.sync()
        // Staged, not applied until open/foreground.
        #expect(ipad.local("reader.theme") == .string(ReaderThemeV2.default.rawValue))
        #expect(ipad.engine.applyStaged(reason: .foreground))
        #expect(ipad.local("reader.theme") == .string("sepia"))
        #expect(ipad.local("reader.show_clock") == .bool(false))
        #expect(ipad.local("reader.font_size") == .int(17), "phone font size must not reach a tablet")

        let feed = try await ipad.pullFeed()
        #expect(feed.contains { $0.key == "reader.theme" && $0.value == .string("sepia") })
        await tablet.revoke(server: server)
    }

    @Test("E2: 409 — the other device's newer value wins and is applied later")
    func conflictBetweenDevices() async throws {
        let phone = E2EDevice(server: server, token: E2EEnv.aToken!, deviceType: .phone, account: "e2e-a")
        try await resetKeys(phone.http)
        try await phone.sync()
        phone.edit("reader.theme", .string("paper"))
        try await phone.sync()

        let tablet = try await TempDevice.login(server: server, user: E2EEnv.aUser!, password: E2EEnv.aPassword!)
        defer { Task { await tablet.revoke(server: server) } }  // also on a throw
        let ipad = E2EDevice(server: server, token: tablet.token, deviceType: .tablet, account: "e2e-a")
        try await ipad.sync()
        ipad.engine.applyStaged(reason: .foreground)

        phone.edit("reader.theme", .string("sepia"))   // pending, base = paper's rev
        ipad.edit("reader.theme", .string("photo"))    // reaches the server first
        try await ipad.sync()
        try await phone.sync()                         // 409 → adopt photo

        #expect(phone.engine.state.pendingChanges().isEmpty)
        #expect(value(try await serverPrefs(phone.http), "reader.theme") == .string("photo"))
        #expect(phone.local("reader.theme") == .string("sepia"), "not applied mid-read")
        phone.engine.applyStaged(reason: .bookOpen)
        #expect(phone.local("reader.theme") == .string("photo"))
        await tablet.revoke(server: server)
    }

    @Test("E3: keep-awake and brightness never leave the device; the server refuses them")
    func neverSyncedKeys() async throws {
        let phone = E2EDevice(server: server, token: E2EEnv.aToken!, deviceType: .phone, account: "e2e-a")
        try await resetKeys(phone.http)
        try await phone.sync()
        phone.defaults.set("never", forKey: ReaderSettingsStore.keepScreenAwakeKey)
        phone.defaults.set(0.4, forKey: ReaderSettingsStore.epubTextBrightnessOffsetKey)
        phone.engine.localDefaultsDidChange()
        phone.edit("reader.show_clock", .bool(false))
        try await phone.sync()
        let bodies = await phone.transport.bodies.joined(separator: "\n")
        #expect(bodies.contains("reader.show_clock"))
        #expect(!bodies.contains("keep_awake") && !bodies.contains("brightness"))

        let direct = try JSONSerialization.data(withJSONObject: ["changes": [["key": "reader.keep_awake", "scope": "global", "value": true]]])
        let refused = try await phone.http.send("PATCH", "/v1/prefs", body: direct)
        #expect(refused.statusCode == 422)
        #expect(String(decoding: refused.body, as: UTF8.self).contains("never_synced"))
    }

    @Test("E4: preferences are per user")
    func perUser() async throws {
        let a = E2EDevice(server: server, token: E2EEnv.aToken!, deviceType: .phone, account: "e2e-a")
        let b = E2EDevice(server: server, token: E2EEnv.bToken!, deviceType: .phone, account: "e2e-b")
        try await resetKeys(a.http)
        try await resetKeys(b.http)
        try await a.sync()
        try await b.sync()
        a.edit("reader.theme", .string("sepia"))
        try await a.sync()
        #expect(value(try await serverPrefs(b.http), "reader.theme") == nil)
        let feed = try await b.pullFeed()
        #expect(!feed.contains { $0.key == "reader.theme" && $0.value == .string("sepia") })
        try await resetKeys(a.http)
    }
}
