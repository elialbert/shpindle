// Purpose: One-shot launch cleanup that removes stored AI settings, provider
// profiles, API keys from Keychain, AI feature-flag overrides, interrupted
// translation job descriptors, and per-book bilingual JSON fields left behind
// by earlier versions of vreader.
//
// Key decisions:
// - Synchronous and idempotent (mirrors ReadingModeMigration.swift): runs in
//   VReaderApp.init() before stores or UI initialize so per-book JSON edits
//   cannot race reader writes.
// - Deletes Keychain entries both by parsed profile UUIDs (from legacy
//   `com.vreader.ai.providerProfiles`) AND by scanning the Keychain service
//   for any account with prefix `com.vreader.ai.`, catching orphaned keys even
//   if UserDefaults was already cleared or corrupted.
// - Never touches non-AI preferences or Keychain entries (deviceId, WebDAV,
//   OPDS, HTTP TTS).
//
// @coordinates-with: KeychainService.swift, PerBookSettings.swift,
//   ReadingModeMigration.swift, VReaderApp.swift

import Foundation
import os

/// Synchronous, idempotent cleanup of legacy AI preferences, Keychain API keys,
/// and per-book bilingual fields.
enum AIRetirementCleanup {

    /// Known legacy UserDefaults keys created by retired AI features.
    static let retiredDefaultsKeys: [String] = [
        "com.vreader.ai.configuration",
        "com.vreader.ai.consentGranted",
        "com.vreader.ai.consentDate",
        "com.vreader.ai.providerProfiles",
        "com.vreader.ai.activeProviderID",
        "com.vreader.ai.providerProfiles.migrated",
        "com.vreader.featureFlags.aiAssistant",
        "com.vreader.featureFlags.bilingualReading",
        "com.vreader.featureFlags.agenticTools",
        "vreader.bookTranslation.interruptedJobs",
    ]

    /// Legacy Keychain account prefix for AI provider API keys.
    static let retiredKeychainAccountPrefix = "com.vreader.ai."

    /// Legacy single-provider Keychain account.
    static let legacyAPIKeyAccount = "com.vreader.ai.apiKey"

    /// Legacy UserDefaults prefix for any remaining AI preference keys.
    private static let retiredDefaultsPrefix = "com.vreader.ai."

    /// Legacy UserDefaults key holding the JSON array of provider profiles.
    private static let legacyProviderProfilesKey = "com.vreader.ai.providerProfiles"

    /// Retired per-book JSON fields written by bilingual reading mode.
    static let retiredPerBookKeys: Set<String> = [
        "bilingualEnabled",
        "bilingualTargetLanguage",
        "bilingualGranularity",
    ]

    private static let logger = Logger(
        subsystem: "com.vreader.app",
        category: "AIRetirementCleanup"
    )

    /// Removes retired AI settings, Keychain items, and per-book bilingual fields.
    /// Synchronous and idempotent — safe to call on every launch.
    static func run(
        defaults: UserDefaults,
        keychain: KeychainService,
        perBookBaseURL: URL
    ) {
        removeKeychainEntries(defaults: defaults, keychain: keychain)
        removeUserDefaultsKeys(defaults: defaults)
        stripPerBookFiles(perBookBaseURL: perBookBaseURL)
    }

    // MARK: - Keychain

    private static func removeKeychainEntries(
        defaults: UserDefaults,
        keychain: KeychainService
    ) {
        // 1. Delete keys for any profile UUIDs still listed in UserDefaults.
        for profileID in legacyProfileIDs(from: defaults) {
            let account = "\(legacyAPIKeyAccount).\(profileID)"
            do {
                try keychain.delete(forAccount: account)
            } catch {
                logger.warning("Failed to delete legacy Keychain item: \(error.localizedDescription, privacy: .private)")
            }
        }

        // 2. Delete the single-profile legacy key.
        do {
            try keychain.delete(forAccount: legacyAPIKeyAccount)
        } catch {
            logger.warning("Failed to delete legacy single Keychain item: \(error.localizedDescription, privacy: .private)")
        }

        // 3. Sweep any remaining items in the service with the `com.vreader.ai.` prefix
        // (covers orphaned per-profile keys whose UserDefaults list was already cleared).
        do {
            let swept = try keychain.deleteItems(withAccountPrefix: retiredKeychainAccountPrefix)
            if swept > 0 {
                logger.info("Removed \(swept, privacy: .public) retired AI Keychain item(s).")
            }
        } catch {
            logger.warning("Failed to sweep retired AI Keychain items: \(error.localizedDescription, privacy: .private)")
        }
    }

    private static func legacyProfileIDs(from defaults: UserDefaults) -> [String] {
        guard let raw = defaults.string(forKey: legacyProviderProfilesKey),
              let data = raw.data(using: .utf8),
              let objects = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return objects.compactMap { $0["id"] as? String }
    }

    // MARK: - UserDefaults

    private static func removeUserDefaultsKeys(defaults: UserDefaults) {
        var keysToRemove = Set(retiredDefaultsKeys)
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(retiredDefaultsPrefix) {
            keysToRemove.insert(key)
        }

        var removedCount = 0
        for key in keysToRemove where defaults.object(forKey: key) != nil {
            defaults.removeObject(forKey: key)
            removedCount += 1
        }
        if removedCount > 0 {
            logger.info("Removed \(removedCount, privacy: .public) retired AI UserDefaults key(s).")
        }
    }

    // MARK: - Per-book files

    private static func stripPerBookFiles(perBookBaseURL: URL) {
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(
            at: perBookBaseURL,
            includingPropertiesForKeys: nil
        ) else { return }

        var rewrittenCount = 0
        for fileURL in entries where fileURL.pathExtension.lowercased() == "json" {
            if stripRetiredKeys(from: fileURL) {
                rewrittenCount += 1
            }
        }
        if rewrittenCount > 0 {
            logger.info("Stripped retired bilingual fields from \(rewrittenCount, privacy: .public) per-book file(s).")
        }
    }

    private static func stripRetiredKeys(from fileURL: URL) -> Bool {
        guard let data = try? Data(contentsOf: fileURL),
              let object = try? JSONSerialization.jsonObject(with: data),
              var dictionary = object as? [String: Any] else {
            return false
        }
        var modified = false
        for key in retiredPerBookKeys where dictionary.removeValue(forKey: key) != nil {
            modified = true
        }
        guard modified,
              let newData = try? JSONSerialization.data(withJSONObject: dictionary),
              (try? newData.write(to: fileURL, options: .atomic)) != nil else {
            return false
        }
        return true
    }
}
