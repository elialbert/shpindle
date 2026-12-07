import Foundation

enum LegacyWebDAVCleanup {
    private struct ProfileID: Decodable {
        let id: UUID
    }

    static func run() {
        let defaults = UserDefaults.standard
        let prefix = "com.vreader.webdav."
        let marker = prefix + "cleanupComplete"
        guard !defaults.bool(forKey: marker) else { return }

        let profilesKey = prefix + "profiles"
        let activeIDKey = prefix + "activeProfileID"
        let profiles = defaults.data(forKey: profilesKey)
            .flatMap { try? JSONDecoder().decode([ProfileID].self, from: $0) } ?? []
        var ids = Set(profiles.map(\.id))
        if let activeID = defaults.string(forKey: activeIDKey).flatMap(UUID.init(uuidString:)) {
            ids.insert(activeID)
        }

        let keychain = KeychainService()
        do {
            for account in ["serverURL", "username", "password"] {
                try keychain.delete(forAccount: prefix + account)
            }
            for id in ids {
                try keychain.delete(forAccount: prefix + "profile.\(id.uuidString).password")
            }
        } catch {
            // Keep the profile IDs available for a retry on the next launch.
            return
        }

        for key in [profilesKey, activeIDKey, prefix + "profilesMigrated.v1", prefix + "wifiOnly"] {
            defaults.removeObject(forKey: key)
        }
        defaults.set(true, forKey: marker)
    }
}
