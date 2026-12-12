// Purpose: Tests for ReaderSettingsStore's calibrator and the unified-value
// preview metrics that ReaderSettingsPanel reads.

import Testing
import Foundation
#if canImport(UIKit)
import UIKit
#endif
@testable import Shpindle

@Suite("ReaderSettingsStoreCalibration")
@MainActor
struct ReaderSettingsStoreCalibrationTests {

    private func makeStore() -> ReaderSettingsStore {
        let suite = "ReaderSettingsStoreCalibrationTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return ReaderSettingsStore(defaults: defaults)
    }

    // MARK: - Calibrator presence

    /// The store exposes a `FontSizeCalibrator` (default profile) — readable
    /// by the EPUB reader.
    @Test func storeExposesCalibratorWithStandardProfile() {
        let s = makeStore()
        #expect(s.calibrator.profile == FontSizeCalibrationProfile.standard)
    }

    #if canImport(UIKit)

    // MARK: - Public properties stay unified-value-based (panel preview guard)

    /// The public `lineSpacingPoints` is NOT changed by WI-2 — it remains the
    /// unified-value formula, which the `ReaderSettingsPanel` preview reads.
    @Test func publicLineSpacingPointsStaysUnifiedValueBased() {
        let s = makeStore()
        s.typography.fontSize = 20
        s.typography.lineSpacing = 1.6
        // unified 20 * (1.6 - 1.0) = 12.0
        #expect(abs(s.lineSpacingPoints - 12.0) < 0.001)
    }

    /// The public `cjkLetterSpacing` is NOT changed by WI-2 — unified-value
    /// formula.
    @Test func publicCJKLetterSpacingStaysUnifiedValueBased() {
        let s = makeStore()
        s.typography.fontSize = 40
        s.typography.cjkSpacing = true
        // unified 40 * 0.05 = 2.0
        #expect(abs(s.cjkLetterSpacing - 2.0) < 0.001)
        s.typography.cjkSpacing = false
        #expect(s.cjkLetterSpacing == 0)
    }

    #endif
}
