import Foundation
import Security
import OSLog
import UIKit

struct ShpindexAccount: Codable, Equatable {
    let serverURL: URL
    let serverName: String
    let userID: String
    let username: String
    let deviceID: String

    var tokenKey: String { Self.key(serverURL, userID) }
    var displayName: String { "\(username) @ \(serverURL.absoluteString)" }

    static func key(_ url: URL, _ identity: String) -> String {
        "\(url.absoluteString)\n\(identity)"
    }
}

protocol ShpindexTokenStoring: Sendable {
    func token(for key: String) async throws -> String?
    func save(_ token: String, for key: String) async throws
    func delete(for key: String) async throws
}

/// An actor so the blocking SecItem calls never run on the main thread.
actor ShpindexKeychain: ShpindexTokenStoring {
    private func query(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.elialbert.shpindle.shpindex",
            kSecAttrAccount as String: key
        ]
    }

    func token(for key: String) throws -> String? {
        var lookup = query(key)
        lookup[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let token = String(data: data, encoding: .utf8) else {
            throw ShpindexAccountError.keychain
        }
        return token
    }

    func save(_ token: String, for key: String) throws {
        let identity = query(key)
        let values = [kSecValueData as String: Data(token.utf8)]
        var status = SecItemUpdate(identity as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            var item = identity.merging(values) { _, new in new }
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ShpindexAccountError.keychain }
    }

    func delete(for key: String) throws {
        let status = SecItemDelete(query(key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ShpindexAccountError.keychain
        }
    }
}

enum ShpindexAccountError: Error {
    case invalidServer
    case missingCredentials
    case incompatibleProtocol
    case keychain
    case invalidResponse
    case serverRetryPending

    var userMessage: String {
        switch self {
        case .invalidServer: "Enter a valid HTTPS server URL."
        case .missingCredentials: "Enter your username and password."
        case .incompatibleProtocol: "This server uses an incompatible sync protocol."
        case .keychain: "Unable to access the saved sign-in in Keychain."
        case .serverRetryPending: "The server asked this device to wait before trying again."
        case .invalidResponse: "The sync server returned an invalid response."
        }
    }

    static func message(for error: Error) -> String {
        if let error = error as? Self { return error.userMessage }
        if error is URLError { return "Couldn’t reach the sync server. Try again later." }
        switch error as? ShpindexSyncError {
        case .unauthorized, .httpError(401, _): return "Sign-in was rejected. Check your credentials."
        case .httpError(403, _): return "The server denied access."
        case .retryAfter(503, _): return "The sync server is temporarily unavailable. Try again later."
        case .retryAfter(429, _), .httpError(429, _): return "Too many requests. Try again later."
        default: return "The sync server request failed."
        }
    }
}

struct ShpindexServerInfo: Decodable {
    // The account flow does not consume any individual server limits.
    struct Limits: Decodable {}

    let name: String
    let version: String
    let apiVersions: [String]
    let syncProtocol: Int
    let minSyncProtocol: Int?
    let limits: Limits
    let features: [String]

    func supportsSyncProtocol(_ version: Int) -> Bool {
        (minSyncProtocol ?? 1) <= version && version <= syncProtocol
    }
}

struct ShpindexLoginRequest: Encodable {
    struct Device: Encodable {
        let id: UUID?
        let platform = "ios"
        let name: String
        let clientVersion: String?

        private enum CodingKeys: String, CodingKey {
            case id, platform, name, clientVersion
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(platform, forKey: .platform)
            try container.encode(name, forKey: .name)
            try container.encode(clientVersion, forKey: .clientVersion)
        }
    }

    let username: String
    let password: String
    let device: Device
}

struct ShpindexLoginResponse: Decodable {
    struct User: Decodable {
        let id: UUID
        let username: String
    }

    let token: String
    let tokenId: UUID
    let deviceId: UUID
    let user: User
    let scopes: [String]
}


@MainActor
struct ShpindexAccountAPI {
    let send: (ShpindexHTTPRequest, URL) async throws -> Data
    private static let logger = TailLogger(subsystem: "com.elialbert.shpindle", category: "ShpindexAccount")

    func logout(server: URL, token: String) async throws {
        _ = try await send(Self.request("POST", server, "/v1/auth/logout", token: token), server)
    }

    func login(server: URL, username: String, password: String, devices: [String: String]) async throws -> ShpindexLoginResponse {
        let initial = try await login(server: server, username: username, password: password, deviceID: nil)
        let key = ShpindexAccount.key(server, initial.user.id.uuidString.lowercased())
        let previousID = devices[key].flatMap(UUID.init(uuidString:))
        guard let previousID, previousID != initial.deviceId else { return initial }

        // The login response is the first authenticated source of the user ID.
        do {
            let reused = try await login(server: server, username: username, password: password, deviceID: previousID)
            guard reused.user.id == initial.user.id else {
                await revokeTemporaryToken(reused.token, server: server)
                throw ShpindexAccountError.invalidResponse
            }
            if initial.deviceId != reused.deviceId {
                do {
                    let path = "/v1/devices/\(initial.deviceId.uuidString.lowercased())"
                    _ = try await send(Self.request("DELETE", server, path, token: initial.token), server)
                } catch {
                    Self.logger.error("Could not delete the provisional sync device")
                    await revokeTemporaryToken(initial.token, server: server, unless: reused.token)
                }
            } else {
                await revokeTemporaryToken(initial.token, server: server, unless: reused.token)
            }
            return reused
        } catch {
            await revokeTemporaryToken(initial.token, server: server)
            throw error
        }
    }

    private func login(server: URL, username: String, password: String, deviceID: UUID?) async throws -> ShpindexLoginResponse {
        let deviceName = String(UIDevice.current.name.unicodeScalars.prefix(255))
        let login = ShpindexLoginRequest(
            username: username, password: password,
            device: .init(
                id: deviceID, name: deviceName.isEmpty ? "iOS device" : deviceName,
                clientVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            )
        )
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let credentials: ShpindexLoginResponse = try await decode(
            Self.request("POST", server, "/v1/auth/login", body: encoder.encode(login)), server: server
        )
        guard !credentials.token.isEmpty else { throw ShpindexAccountError.invalidResponse }
        return credentials
    }

    func revokeTemporaryToken(_ token: String, server: URL, unless retainedToken: String? = nil) async {
        guard token != retainedToken else { return }
        do {
            try await logout(server: server, token: token)
        } catch {
            Self.logger.error("Could not revoke the temporary sync token")
        }
    }

    static func serverURL(_ text: String) throws -> URL {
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

    static func request(
        _ method: String, _ server: URL, _ path: String, token: String? = nil, body: Data? = nil
    ) -> ShpindexHTTPRequest {
        var headers = ["Accept": "application/json"]
        if let token { headers["Authorization"] = "Bearer \(token)" }
        if body != nil { headers["Content-Type"] = "application/json" }
        return .init(method: method, url: server.appending(path: path), headers: headers, body: body)
    }

    func decode<Value: Decodable>(_ request: ShpindexHTTPRequest, server: URL) async throws -> Value {
        let data = try await send(request, server)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return try decoder.decode(Value.self, from: data)
        } catch {
            throw ShpindexAccountError.invalidResponse
        }
    }
}
