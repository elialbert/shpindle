import Foundation
import Testing

extension Tag {
    /// Excluded from the `Fast` test plan (known-flaky, crashing, or slow).
    @Tag static var quarantined: Self
    /// Excluded from the `Fast` test plan (DebugBridge tooling tests).
    @Tag static var debugBridge: Self
}

/// True when running under the `Fast` Xcode test plan.
///
/// Checked via both the explicit `SHPINDLE_FAST_PLAN` env var declared in
/// `TestPlans/Fast.xctestplan` and Xcode's built-in `XCODE_TEST_PLAN_NAME`.
var isFastTestPlan: Bool {
    let env = ProcessInfo.processInfo.environment
    return env["SHPINDLE_FAST_PLAN"] == "1" || env["XCODE_TEST_PLAN_NAME"] == "Fast"
}
