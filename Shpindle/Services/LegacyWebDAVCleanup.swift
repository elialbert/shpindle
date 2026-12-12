import Foundation

enum LegacyWebDAVCleanup {
    private struct ProfileID: Decodable {
        let id: UUID
    }

    static func run(
        defaults: UserDefaults = .standard,
        keychain: KeychainService = KeychainService()
    ) {
        let prefix = "com.vreader.webdav."
        let marker = prefix + "cleanupComplete"
        guard !defaults.bool(forKey: marker) else { return }

        let profilesKey = prefix + "profiles"
        let activeIDKey = prefix + "activeProfileID"
        let profilesData = defaults.data(forKey: profilesKey)
        let decoded = profilesData.flatMap { try? JSONDecoder().decode([ProfileID].self, from: $0) }
        // Profiles JSON present but unreadable: the per-profile password items
        // can't be named, so sweep them all by prefix instead of orphaning them.
        let profilesUnreadable = profilesData != nil && decoded == nil
        let profiles = decoded ?? []
        var ids = Set(profiles.map(\.id))
        if let activeID = defaults.string(forKey: activeIDKey).flatMap(UUID.init(uuidString:)) {
            ids.insert(activeID)
        }

        do {
            if profilesUnreadable {
                try keychain.deleteAccounts(withPrefix: prefix)
            }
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
