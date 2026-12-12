import Testing
import Foundation
@testable import Shpindle

@Suite("LegacyWebDAVCleanup")
struct LegacyWebDAVCleanupTests {
    private let prefix = "com.vreader.webdav."

    private func makeDefaults() -> UserDefaults {
        let name = "webdav-cleanup-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func undecodableProfilesStillRemovesProfilePasswords() throws {
        let defaults = makeDefaults()
        let keychain = KeychainService(serviceIdentifier: "com.shpindle.test.\(UUID().uuidString)")
        let orphan = prefix + "profile.\(UUID().uuidString).password"
        try keychain.saveString("pw", forAccount: orphan)
        try keychain.saveString("keep", forAccount: "unrelated")
        defaults.set(Data("not json".utf8), forKey: prefix + "profiles")

        LegacyWebDAVCleanup.run(defaults: defaults, keychain: keychain)

        #expect(try keychain.readString(forAccount: orphan) == nil)
        #expect(try keychain.readString(forAccount: "unrelated") == "keep")
        #expect(defaults.data(forKey: prefix + "profiles") == nil)
        #expect(defaults.bool(forKey: prefix + "cleanupComplete"))
        try? keychain.delete(forAccount: "unrelated")
    }

    @Test func decodableProfilesRemovePasswords() throws {
        let defaults = makeDefaults()
        let keychain = KeychainService(serviceIdentifier: "com.shpindle.test.\(UUID().uuidString)")
        let id = UUID()
        let account = prefix + "profile.\(id.uuidString).password"
        try keychain.saveString("pw", forAccount: account)
        defaults.set(Data("[{\"id\":\"\(id.uuidString)\"}]".utf8), forKey: prefix + "profiles")

        LegacyWebDAVCleanup.run(defaults: defaults, keychain: keychain)

        #expect(try keychain.readString(forAccount: account) == nil)
        #expect(defaults.bool(forKey: prefix + "cleanupComplete"))
    }
}
