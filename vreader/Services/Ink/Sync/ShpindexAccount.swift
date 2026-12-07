import Foundation
import Security

struct ShpindexAccount: Codable, Equatable {
    let serverURL: URL
    let serverName: String
    let userID: String
    let username: String
    let deviceID: String

    var tokenKey: String { Self.key(serverURL, userID) }
    var deviceKey: String { Self.key(serverURL, username) }

    private static func key(_ url: URL, _ identity: String) -> String {
        "\(url.absoluteString)\n\(identity)"
    }
}

@MainActor
protocol ShpindexTokenStoring {
    func token(for key: String) throws -> String?
    func save(_ token: String, for key: String) throws
    func delete(for key: String) throws
}

struct ShpindexKeychain: ShpindexTokenStoring {
    private func query(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.vreader.app.shpindex",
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

    var userMessage: String {
        switch self {
        case .invalidServer: "Enter a valid HTTPS server URL."
        case .missingCredentials: "Enter your username and password."
        case .incompatibleProtocol: "This server uses an incompatible sync protocol."
        case .keychain: "Unable to access the saved sign-in in Keychain."
        case .invalidResponse: "The sync server returned an invalid response."
        }
    }

    static func message(for error: Error) -> String {
        if let error = error as? Self { return error.userMessage }
        if error is URLError { return "Couldn’t reach the sync server. Try again later." }
        switch error as? ShpindexSyncError {
        case .unauthorized, .httpError(401, _): return "Sign-in was rejected. Check your credentials."
        case .httpError(403, _): return "The server denied access."
        case .httpError(429, _): return "Too many requests. Try again later."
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
