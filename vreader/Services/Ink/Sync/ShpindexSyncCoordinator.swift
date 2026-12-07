import Foundation
import Observation
import OSLog
import SwiftUI
import UIKit

@MainActor
@Observable
final class ShpindexSyncCoordinator {
    typealias Sync = @MainActor () async throws -> Void
    typealias Delay = @Sendable (Duration) async throws -> Void

    private static let accountKey = "shpindex.account"
    private static let devicesKey = "shpindex.devices"
    private static let reLoginKey = "shpindex.requiresSignIn"
    private static let lastSyncKey = "shpindex.lastSync"
    static let reLoginMessage = "Signed out. Please sign in again."
    private static let logger = Logger(subsystem: "com.vreader.app", category: "ShpindexAccount")

    private(set) var account: ShpindexAccount?
    private(set) var serverName: String?
    private(set) var requiresSignIn: Bool
    private(set) var lastSync: Date?
    private(set) var lastError: String?
    private(set) var isUpdatingAccount = false
    private(set) var inkRevision = 0

    private let defaults: UserDefaults
    private let tokens: any ShpindexTokenStoring
    private let transport: any ShpindexHTTPTransport
    private let makeSync: (URL, String) -> Sync
    private let delay: Delay
    private let clock = ContinuousClock()
    @ObservationIgnored private var sync: Sync?
    @ObservationIgnored private var cycle: Task<Void, Never>?
    @ObservationIgnored private var editTimer: Task<Void, Never>?
    @ObservationIgnored private var pending = false
    @ObservationIgnored private var retryAfter: ContinuousClock.Instant?
    @ObservationIgnored private var consecutiveFailures = 0

    convenience init(
        store: any InkPersisting,
        defaults: UserDefaults = .standard,
        tokens: any ShpindexTokenStoring = ShpindexKeychain(),
        transport: any ShpindexHTTPTransport = URLSessionShpindexTransport()
    ) {
        self.init(defaults: defaults, tokens: tokens, transport: transport, makeSync: { url, token in
            let client = ShpindexInkSyncClient(
                baseURL: url, bearerToken: token, transport: transport, store: store
            )
            return { _ = try await client.syncAll() }
        })
    }

    init(
        defaults: UserDefaults = .standard,
        tokens: any ShpindexTokenStoring,
        transport: any ShpindexHTTPTransport,
        makeSync: @escaping (URL, String) -> Sync,
        delay: @escaping Delay = { try await Task.sleep(for: $0) }
    ) {
        self.defaults = defaults
        self.tokens = tokens
        self.transport = transport
        self.makeSync = makeSync
        self.delay = delay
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
        guard !isUpdatingAccount, account == nil || requiresSignIn else { return }
        isUpdatingAccount = true
        lastError = nil
        serverName = nil
        defer { isUpdatingAccount = false }

        do {
            let url = try Self.serverURL(server)
            let username = username.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !username.isEmpty, !password.isEmpty else { throw ShpindexAccountError.missingCredentials }
            let info: ShpindexServerInfo = try await decode(request("GET", url, "/v1/server"))
            serverName = info.name
            guard info.supportsSyncProtocol(1) else { throw ShpindexAccountError.incompatibleProtocol }

            let devices = defaults.dictionary(forKey: Self.devicesKey) as? [String: String] ?? [:]
            let alias = "\(url.absoluteString)\n\(username)"
            let deviceName = String(UIDevice.current.name.unicodeScalars.prefix(255))
            let login = ShpindexLoginRequest(
                username: username,
                password: password,
                device: .init(
                    id: devices[alias].flatMap(UUID.init(uuidString:)),
                    name: deviceName.isEmpty ? "iOS device" : deviceName,
                    clientVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                )
            )
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            let credentials: ShpindexLoginResponse = try await decode(
                request("POST", url, "/v1/auth/login", body: encoder.encode(login))
            )
            guard !credentials.token.isEmpty else {
                throw ShpindexAccountError.invalidResponse
            }
            let saved = ShpindexAccount(
                serverURL: url, serverName: info.name, userID: credentials.user.id.uuidString.lowercased(),
                username: username, deviceID: credentials.deviceId.uuidString.lowercased()
            )
            let metadata = try JSONEncoder().encode(saved)
            try tokens.save(credentials.token, for: saved.tokenKey)
            defaults.set(metadata, forKey: Self.accountKey)
            defaults.set(devices.merging([saved.deviceKey: saved.deviceID]) { _, new in new }, forKey: Self.devicesKey)
            defaults.removeObject(forKey: Self.reLoginKey)
            if account?.tokenKey != saved.tokenKey {
                lastSync = nil
                defaults.removeObject(forKey: Self.lastSyncKey)
            }
            account = saved
            requiresSignIn = false
            retryAfter = nil
            consecutiveFailures = 0
            sync = makeSync(url, credentials.token)
        } catch {
            lastError = ShpindexAccountError.message(for: error)
        }
    }

    func signOut() async {
        guard !isUpdatingAccount, let account else { return }
        isUpdatingAccount = true
        defer { isUpdatingAccount = false }
        lastError = nil
        sync = nil
        pending = false
        editTimer?.cancel()
        cycle?.cancel()
        await cycle?.value

        do {
            if let token = try tokens.token(for: account.tokenKey) {
                _ = try await send(request("POST", account.serverURL, "/v1/auth/logout", token: token))
            }
        } catch {
            lastError = ShpindexAccountError.message(for: error)
        }
        do {
            try tokens.delete(for: account.tokenKey)
            self.account = nil
            requiresSignIn = false
            serverName = nil
            lastSync = nil
            defaults.removeObject(forKey: Self.accountKey)
            defaults.removeObject(forKey: Self.reLoginKey)
            defaults.removeObject(forKey: Self.lastSyncKey)
        } catch {
            requiresSignIn = true
            defaults.set(true, forKey: Self.reLoginKey)
            lastError = ShpindexAccountError.keychain.userMessage
        }
    }

    @discardableResult
    func requestSync() -> Task<Void, Never>? {
        guard !isUpdatingAccount, !requiresSignIn, let account else { return nil }
        if sync == nil {
            do {
                guard let token = try tokens.token(for: account.tokenKey) else {
                    markUnauthorized()
                    return nil
                }
                sync = makeSync(account.serverURL, token)
            } catch {
                lastError = ShpindexAccountError.message(for: error)
                return nil
            }
        }
        if let retryAfter, clock.now < retryAfter { return nil }
        if let cycle {
            pending = true
            return cycle
        }
        let task = Task { await runCycles() }
        cycle = task
        return task
    }

    @discardableResult
    func localInkDidChange() -> Task<Void, Never>? {
        guard account != nil, !requiresSignIn, !isUpdatingAccount else { return nil }
        editTimer?.cancel()
        let task = Task { [weak self, delay] in
            do {
                try await delay(.seconds(3))
                try Task.checkCancellation()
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

    private func runCycles() async {
        defer {
            cycle = nil
            pending = false
        }
        repeat {
            pending = false
            guard let sync, !Task.isCancelled else { return }
            do {
                try await sync()
                guard !Task.isCancelled else { return }
                lastSync = Date()
                defaults.set(lastSync, forKey: Self.lastSyncKey)
                lastError = nil
                retryAfter = nil
                consecutiveFailures = 0
                inkRevision += 1
            } catch {
                // A cycle may have applied pull pages before a later request fails.
                inkRevision += 1
                guard !Task.isCancelled else { return }
                if (error as? ShpindexSyncError) == .unauthorized {
                    markUnauthorized()
                } else {
                    lastError = ShpindexAccountError.message(for: error)
                    consecutiveFailures = min(consecutiveFailures + 1, 6)
                    retryAfter = clock.now.advanced(by: .seconds(5 * (1 << consecutiveFailures)))
                }
                return
            }
        } while pending
    }

    private func markUnauthorized() {
        sync = nil
        editTimer?.cancel()
        requiresSignIn = true
        defaults.set(true, forKey: Self.reLoginKey)
        lastError = Self.reLoginMessage
        if let account {
            do {
                try tokens.delete(for: account.tokenKey)
            } catch {
                Self.logger.error("Could not delete the invalid sync token from Keychain")
            }
        }
    }

    private static func serverURL(_ text: String) throws -> URL {
        guard var components = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            throw ShpindexAccountError.invalidServer
        }
        components.scheme = "https"
        components.host = host.lowercased()
        if components.port == 443 { components.port = nil }
        while components.percentEncodedPath.hasSuffix("/") {
            components.percentEncodedPath.removeLast()
        }
        guard let url = components.url else { throw ShpindexAccountError.invalidServer }
        return url
    }

    private func request(
        _ method: String, _ server: URL, _ path: String, token: String? = nil, body: Data? = nil
    ) -> ShpindexHTTPRequest {
        var headers = ["Accept": "application/json"]
        if let token { headers["Authorization"] = "Bearer \(token)" }
        if body != nil { headers["Content-Type"] = "application/json" }
        return .init(method: method, url: server.appending(path: path), headers: headers, body: body)
    }

    private func send(_ request: ShpindexHTTPRequest) async throws -> Data {
        let response = try await transport.send(request)
        guard (200..<300).contains(response.statusCode) else {
            throw ShpindexSyncError.httpError(statusCode: response.statusCode, message: "")
        }
        return response.body
    }

    private func decode<Value: Decodable>(_ request: ShpindexHTTPRequest) async throws -> Value {
        let data = try await send(request)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return try decoder.decode(Value.self, from: data)
        } catch {
            throw ShpindexAccountError.invalidResponse
        }
    }
}

extension EnvironmentValues {
    @Entry var shpindexSync: ShpindexSyncCoordinator?
}
