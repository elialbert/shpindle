// Purpose: Tests for AIRetirementCleanup — retired AI defaults, Keychain keys,
// and per-book bilingual JSON fields are removed; unrelated data survives.

import Testing
import Foundation
@testable import vreader

@Suite("AIRetirementCleanup")
struct AIRetirementCleanupTests {

    private func makeDefaults() -> UserDefaults {
        let name = "AIRetirementCleanupTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func makeKeychain() -> KeychainService {
        KeychainService(serviceIdentifier: "com.vreader.test.\(UUID().uuidString)")
    }

    private func makeDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ai-retire-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func removesRetiredDefaultsAndKeepsOthers() throws {
        let defaults = makeDefaults()
        defaults.set(true, forKey: "com.vreader.ai.consentGranted")
        defaults.set("x", forKey: "com.vreader.ai.somethingUnknown")
        defaults.set(true, forKey: "com.vreader.featureFlags.bilingualReading")
        defaults.set(Data([1]), forKey: "vreader.bookTranslation.interruptedJobs")
        defaults.set("sepia", forKey: "readerTheme")
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        AIRetirementCleanup.run(defaults: defaults, keychain: makeKeychain(), perBookBaseURL: dir)

        #expect(defaults.object(forKey: "com.vreader.ai.consentGranted") == nil)
        #expect(defaults.object(forKey: "com.vreader.ai.somethingUnknown") == nil)
        #expect(defaults.object(forKey: "com.vreader.featureFlags.bilingualReading") == nil)
        #expect(defaults.object(forKey: "vreader.bookTranslation.interruptedJobs") == nil)
        #expect(defaults.string(forKey: "readerTheme") == "sepia")
    }

    @Test func deletesKeychainKeysIncludingOrphansButNotOthers() throws {
        let keychain = makeKeychain()
        let defaults = makeDefaults()
        let profileID = UUID().uuidString
        let profileJSON = "[{\"id\":\"\(profileID)\"}]"
        defaults.set(profileJSON, forKey: "com.vreader.ai.providerProfiles")
        try keychain.saveString("k1", forAccount: "com.vreader.ai.apiKey.\(profileID)")
        try keychain.saveString("k2", forAccount: "com.vreader.ai.apiKey")
        try keychain.saveString("k3", forAccount: "com.vreader.ai.apiKey.orphan")
        try keychain.saveString("keep", forAccount: "com.vreader.webdav.password")
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        AIRetirementCleanup.run(defaults: defaults, keychain: keychain, perBookBaseURL: dir)

        #expect(try keychain.readString(forAccount: "com.vreader.ai.apiKey.\(profileID)") == nil)
        #expect(try keychain.readString(forAccount: "com.vreader.ai.apiKey") == nil)
        #expect(try keychain.readString(forAccount: "com.vreader.ai.apiKey.orphan") == nil)
        #expect(try keychain.readString(forAccount: "com.vreader.webdav.password") == "keep")
        try? keychain.delete(forAccount: "com.vreader.webdav.password")
    }

    @Test func stripsBilingualKeysFromPerBookJSONAndIsIdempotent() throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("book.json")
        let legacy = "{\"fontSize\":20,\"bilingualEnabled\":true,"
            + "\"bilingualTargetLanguage\":\"zh\",\"bilingualGranularity\":\"paragraph\"}"
        try Data(legacy.utf8).write(to: file)

        for _ in 0..<2 {
            AIRetirementCleanup.run(
                defaults: makeDefaults(), keychain: makeKeychain(), perBookBaseURL: dir)
        }

        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        let dict = try #require(object as? [String: Any])
        #expect(dict["fontSize"] as? Int == 20)
        #expect(dict["bilingualEnabled"] == nil)
        #expect(dict["bilingualTargetLanguage"] == nil)
        #expect(dict["bilingualGranularity"] == nil)
    }

    @Test func missingPerBookDirectoryIsHarmless() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("does-not-exist-\(UUID().uuidString)")
        AIRetirementCleanup.run(
            defaults: makeDefaults(), keychain: makeKeychain(), perBookBaseURL: missing)
    }
}
