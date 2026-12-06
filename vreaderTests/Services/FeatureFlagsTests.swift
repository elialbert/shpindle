// Purpose: Tests for FeatureFlags — defaults per environment, runtime overrides,
// shared singleton behavior, UserDefaults persistence.

import Testing
import Foundation
@testable import vreader

@Suite("FeatureFlags")
struct FeatureFlagsTests {

    // MARK: - Default Values in Prod

    @Test func syncDefaultOffInProd() {
        let flags = FeatureFlags(environment: .prod)
        #expect(flags.isEnabled(.sync) == false)
    }

    // Feature #42 Phase 2 (human-gated G2 flip 2026-06-02): convert-on-import is
    // now default ON in every environment.
    @Test func kindleConvertOnImportDefaultOn() {
        for env in [AppEnvironment.prod, .staging, .dev] {
            #expect(FeatureFlags(environment: env).isEnabled(.kindleConvertOnImport) == true)
        }
    }

    @Test func kindleConvertOnImportHonorsOverride() {
        let flags = FeatureFlags(environment: .prod)
        // Persisted-revertable (symmetric with readiumEPUBEngine): a user can turn
        // convert-on-import OFF to keep native Foliate-rendered Kindle.
        flags.setOverride(false, for: .kindleConvertOnImport)
        #expect(flags.isEnabled(.kindleConvertOnImport) == false)
        flags.setOverride(true, for: .kindleConvertOnImport)
        #expect(flags.isEnabled(.kindleConvertOnImport) == true)
    }

    @Test func searchIndexingVerboseLogsDefaultOffInProd() {
        let flags = FeatureFlags(environment: .prod)
        #expect(flags.isEnabled(.searchIndexingVerboseLogs) == false)
    }

    // MARK: - Default Values in Dev

    @Test func syncDefaultOffInDev() {
        let flags = FeatureFlags(environment: .dev)
        #expect(flags.isEnabled(.sync) == false)
    }

    @Test func searchIndexingVerboseLogsDefaultOnInDev() {
        let flags = FeatureFlags(environment: .dev)
        #expect(flags.isEnabled(.searchIndexingVerboseLogs) == true)
    }

    // MARK: - Default Values in Staging

    @Test func searchIndexingVerboseLogsDefaultOnInStaging() {
        let flags = FeatureFlags(environment: .staging)
        #expect(flags.isEnabled(.searchIndexingVerboseLogs) == true)
    }

    // MARK: - Runtime Overrides

    @Test func overrideSyncOn() {
        let flags = FeatureFlags(environment: .prod)
        flags.setOverride(true, for: .sync)
        #expect(flags.isEnabled(.sync) == true)
    }

    @Test func overrideSearchIndexingVerboseLogsOff() {
        let flags = FeatureFlags(environment: .dev)
        flags.setOverride(false, for: .searchIndexingVerboseLogs)
        #expect(flags.isEnabled(.searchIndexingVerboseLogs) == false)
    }

    @Test func removeOverrideRestoresDefault() {
        let flags = FeatureFlags(environment: .prod)
        flags.setOverride(true, for: .sync)
        #expect(flags.isEnabled(.sync) == true)
        flags.removeOverride(for: .sync)
        #expect(flags.isEnabled(.sync) == false)
    }

    @Test func removeOverrideForNonexistentKey() {
        // Should not crash
        let flags = FeatureFlags(environment: .prod)
        flags.removeOverride(for: .sync)
        #expect(flags.isEnabled(.sync) == false)
    }

    @Test func clearAllOverrides() {
        let flags = FeatureFlags(environment: .prod)
        flags.setOverride(true, for: .searchIndexingVerboseLogs)
        flags.setOverride(true, for: .sync)
        flags.clearAllOverrides()
        #expect(flags.isEnabled(.searchIndexingVerboseLogs) == false)
        #expect(flags.isEnabled(.sync) == false)
    }

    // MARK: - Multiple Overrides

    @Test func multipleOverridesIndependent() {
        let flags = FeatureFlags(environment: .prod)
        flags.setOverride(true, for: .searchIndexingVerboseLogs)
        flags.setOverride(false, for: .sync)
        #expect(flags.isEnabled(.searchIndexingVerboseLogs) == true)
        #expect(flags.isEnabled(.sync) == false)
    }

    @Test func overrideCanBeToggled() {
        let flags = FeatureFlags(environment: .prod)
        flags.setOverride(true, for: .sync)
        #expect(flags.isEnabled(.sync) == true)
        flags.setOverride(false, for: .sync)
        #expect(flags.isEnabled(.sync) == false)
    }

    // MARK: - Sendable

    @Test func featureFlagsIsSendable() {
        let flags: any Sendable = FeatureFlags(environment: .prod)
        #expect(flags is FeatureFlags)
    }

    // MARK: - Flag Enum

    @Test func flagKeysAreExhaustive() {
        #expect(FeatureFlagKey.allCases.count == 4)
        #expect(FeatureFlagKey.allCases.contains(.sync))
        #expect(FeatureFlagKey.allCases.contains(.searchIndexingVerboseLogs))
        #expect(FeatureFlagKey.allCases.contains(.readiumEPUBEngine))
        #expect(FeatureFlagKey.allCases.contains(.kindleConvertOnImport))
    }

    // MARK: - Feature #42: readiumEPUBEngine

    @Test func readiumEPUBEngineDefaultsOnInAllEnvironments() {
        // Feature #42 WI-14 (human-gated G2, 2026-06-01): default ON everywhere —
        // the Readium navigator is now the default reflowable EPUB engine. The
        // pre-flip default was OFF (EPUBWebViewBridge); the G2 sign-off moved it.
        for env in AppEnvironment.allCases {
            let flags = FeatureFlags(environment: env)
            #expect(flags.readiumEPUBEngine == true)
            #expect(flags.isEnabled(.readiumEPUBEngine) == true)
        }
    }

    @Test func readiumEPUBEngineOverrideCanDisable() {
        // Post-WI-14 the default is ON; a user can still revert to the legacy
        // `EPUBWebViewBridge` by setting the persisted override OFF. Removing the
        // override restores the default (now ON).
        let flags = FeatureFlags(environment: .prod)
        flags.setOverride(false, for: .readiumEPUBEngine)
        #expect(flags.readiumEPUBEngine == false)
        flags.removeOverride(for: .readiumEPUBEngine)
        #expect(flags.readiumEPUBEngine == true)
    }

    @Test func readiumEPUBEngineOverridePersists() {
        // WI-14 (Codex audit Low): the persisted OFF override must survive a
        // reload, beating the new ON default — this is the path a user who
        // reverts to the legacy `EPUBWebViewBridge` relies on. Persist `false`
        // (NOT the ON default) so the reload assertion is discriminating: a
        // regression dropping `.readiumEPUBEngine` from `persistedFlags` would
        // make the reload read the ON default and fail this test.
        let suiteName = "test.readiumEPUBEngine.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let flags = FeatureFlags(environment: .prod, persistenceDefaults: defaults)
        flags.setOverride(false, for: .readiumEPUBEngine)
        #expect(defaults.bool(forKey: "com.vreader.featureFlags.readiumEPUBEngine") == false)

        // A fresh instance over the same defaults reads the persisted OFF
        // override, beating the new ON default.
        let reloaded = FeatureFlags(environment: .prod, persistenceDefaults: defaults)
        #expect(reloaded.readiumEPUBEngine == false)
        // Removing the persisted override restores the new ON default.
        reloaded.removeOverride(for: .readiumEPUBEngine)
        #expect(reloaded.readiumEPUBEngine == true)
    }

    @Test func kindleConvertOnImportOverridePersists() {
        // Feature #42 Phase 2 G2 flip: the persisted OFF override must survive a
        // reload, beating the new ON default — the path a user who keeps native
        // Foliate-rendered Kindle relies on. Discriminating (persist `false`): a
        // regression dropping `.kindleConvertOnImport` from `persistedFlags` would
        // make the reload read the ON default and fail.
        let suiteName = "test.kindleConvertOnImport.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let flags = FeatureFlags(environment: .prod, persistenceDefaults: defaults)
        flags.setOverride(false, for: .kindleConvertOnImport)
        #expect(defaults.bool(forKey: "com.vreader.featureFlags.kindleConvertOnImport") == false)

        let reloaded = FeatureFlags(environment: .prod, persistenceDefaults: defaults)
        #expect(reloaded.isEnabled(.kindleConvertOnImport) == false)
        reloaded.removeOverride(for: .kindleConvertOnImport)
        #expect(reloaded.isEnabled(.kindleConvertOnImport) == true)
    }

    // MARK: - Shared Singleton (Issue 1)

    @Test func sharedInstanceReflectsOverride() {
        // Configure shared for test
        FeatureFlags.shared.configure(environment: .prod)
        FeatureFlags.shared.clearAllOverrides()

        // Set override on shared
        FeatureFlags.shared.setOverride(true, for: .sync)

        // Read from the same shared — should see the change
        #expect(FeatureFlags.shared.isEnabled(.sync) == true)

        // Clean up
        FeatureFlags.shared.clearAllOverrides()
    }

    @Test func defaultValuesPreserved() {
        let flags = FeatureFlags(environment: .prod)
        #expect(flags.isEnabled(.sync) == false)
        #expect(flags.isEnabled(.searchIndexingVerboseLogs) == false)

        let devFlags = FeatureFlags(environment: .dev)
        #expect(devFlags.isEnabled(.searchIndexingVerboseLogs) == true)
    }

    @Test func nonPersistedFlagDoesNotWriteToDefaults() {
        let suiteName = "com.vreader.test.featureflags.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!

        let flags = FeatureFlags(environment: .prod, persistenceDefaults: defaults)
        flags.setOverride(true, for: .sync)

        // sync flag should NOT be persisted to UserDefaults
        #expect(defaults.object(forKey: "com.vreader.featureFlags.sync") == nil)

        // Clean up
        defaults.removePersistentDomain(forName: suiteName)
    }

    // MARK: - Convenience Accessors

    @Test func convenienceAccessorsMatchIsEnabled() {
        let flags = FeatureFlags(environment: .prod)
        flags.setOverride(true, for: .sync)
        #expect(flags.sync == flags.isEnabled(.sync))
        #expect(flags.searchIndexingVerboseLogs == flags.isEnabled(.searchIndexingVerboseLogs))
    }
}
