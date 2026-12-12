// Purpose: Tests for FeatureFlags — defaults per environment, runtime overrides,
// shared singleton behavior, UserDefaults persistence.

import Testing
import Foundation
@testable import Shpindle

@Suite("FeatureFlags")
struct FeatureFlagsTests {

    // MARK: - Default Values in Prod

    @Test func searchIndexingVerboseLogsDefaultOffInProd() {
        let flags = FeatureFlags(environment: .prod)
        #expect(flags.isEnabled(.searchIndexingVerboseLogs) == false)
    }

    // MARK: - Default Values in Dev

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

    @Test func overrideSearchIndexingVerboseLogsOff() {
        let flags = FeatureFlags(environment: .dev)
        flags.setOverride(false, for: .searchIndexingVerboseLogs)
        #expect(flags.isEnabled(.searchIndexingVerboseLogs) == false)
    }

    @Test func removeOverrideRestoresDefault() {
        let flags = FeatureFlags(environment: .prod)
        flags.setOverride(true, for: .searchIndexingVerboseLogs)
        #expect(flags.isEnabled(.searchIndexingVerboseLogs) == true)
        flags.removeOverride(for: .searchIndexingVerboseLogs)
        #expect(flags.isEnabled(.searchIndexingVerboseLogs) == false)
    }

    @Test func removeOverrideForNonexistentKey() {
        // Should not crash
        let flags = FeatureFlags(environment: .prod)
        flags.removeOverride(for: .searchIndexingVerboseLogs)
        #expect(flags.isEnabled(.searchIndexingVerboseLogs) == false)
    }

    @Test func clearAllOverrides() {
        let flags = FeatureFlags(environment: .prod)
        flags.setOverride(true, for: .searchIndexingVerboseLogs)
        flags.clearAllOverrides()
        #expect(flags.isEnabled(.searchIndexingVerboseLogs) == false)
    }

    @Test func overrideCanBeToggled() {
        let flags = FeatureFlags(environment: .prod)
        flags.setOverride(true, for: .searchIndexingVerboseLogs)
        #expect(flags.isEnabled(.searchIndexingVerboseLogs) == true)
        flags.setOverride(false, for: .searchIndexingVerboseLogs)
        #expect(flags.isEnabled(.searchIndexingVerboseLogs) == false)
    }

    // MARK: - Sendable

    @Test func featureFlagsIsSendable() {
        let flags: any Sendable = FeatureFlags(environment: .prod)
        #expect(flags is FeatureFlags)
    }

    // MARK: - Flag Enum

    @Test func flagKeysAreExhaustive() {
        #expect(FeatureFlagKey.allCases == [.searchIndexingVerboseLogs])
    }

    // MARK: - Shared Singleton (Issue 1)

    @Test func sharedInstanceReflectsOverride() {
        // Configure shared for test
        FeatureFlags.shared.configure(environment: .prod)
        FeatureFlags.shared.clearAllOverrides()

        // Set override on shared
        FeatureFlags.shared.setOverride(true, for: .searchIndexingVerboseLogs)

        // Read from the same shared — should see the change
        #expect(FeatureFlags.shared.isEnabled(.searchIndexingVerboseLogs) == true)

        // Clean up
        FeatureFlags.shared.clearAllOverrides()
    }

    @Test func defaultValuesPreserved() {
        let flags = FeatureFlags(environment: .prod)
        #expect(flags.isEnabled(.searchIndexingVerboseLogs) == false)

        let devFlags = FeatureFlags(environment: .dev)
        #expect(devFlags.isEnabled(.searchIndexingVerboseLogs) == true)
    }

    @Test func nonPersistedFlagDoesNotWriteToDefaults() {
        let suiteName = "com.shpindle.test.featureflags.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!

        let flags = FeatureFlags(environment: .prod, persistenceDefaults: defaults)
        flags.setOverride(true, for: .searchIndexingVerboseLogs)

        // A non-persisted flag must NOT be written to UserDefaults
        #expect(defaults.object(forKey: "com.vreader.featureFlags.searchIndexingVerboseLogs") == nil)

        // Clean up
        defaults.removePersistentDomain(forName: suiteName)
    }

    // MARK: - Convenience Accessors

    @Test func convenienceAccessorsMatchIsEnabled() {
        let flags = FeatureFlags(environment: .prod)
        flags.setOverride(true, for: .searchIndexingVerboseLogs)
        #expect(flags.searchIndexingVerboseLogs == flags.isEnabled(.searchIndexingVerboseLogs))
    }
}
