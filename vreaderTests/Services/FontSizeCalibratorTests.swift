// Purpose: Tests for FontSizeCalibrator — the pure unified→per-renderer
// font-size mapper. Feature #70 WI-1.
//
// Calibration derivation (how FontSizeCalibrationProfile.standard's
// multipliers are obtained):
//   1. Render a fixed reference string at unified size 24 in each of the
//      three renderers on iPhone 17 Pro Simulator at the DEFAULT content-size
//      category (UIContentSizeCategory.large).
//   2. Capture the rendered cap-height (TXT/MD via UIFont.capHeight;
//      EPUB via getBoundingClientRect on a measurement span).
//   3. multiplier(T) = capHeight(txt) / capHeight(T) — the factor that makes
//      T's rendered glyph match TXT's.
//   4. Encode the ratios as the Double fields of
//      FontSizeCalibrationProfile.standard; txt is 1.0 by construction.
//
// The shipped multipliers are sim-measured (bug #280, iPhone 17 Pro,
// 2026-05-30) via a direct cap-height comparison — see
// FontSizeCalibrationMeasurementTests for the live-WKWebView measurement that
// derives them. Measured at the reference unified size 24:
//   - txt/md = 1.0 (UITextView anchor; at the default content-size category
//     the UIFontMetrics wrap is the identity, so MD shares TXT's metric).
//   - epub = 1.0 — the `-apple-system` CSS stack resolves to the SAME SF Pro
//     face UIKit uses and 1 CSS px = 1 UIKit point, so EPUB is already at
//     cap-height parity with TXT (measured 16.910 / 16.906 = 1.0002). The
//     prior 1.12 over-inflated EPUB by 12% (bug #280's "too large" report).
// Only the field literals in FontSizeCalibrationProfile.standard change
// when re-tuning — the architecture is unaffected.

import Testing
import Foundation
@testable import vreader

@Suite("FontSizeCalibrator")
struct FontSizeCalibratorTests {

    /// All-1.0 probe profile — the calibrator must be the identity for every
    /// target when no multiplier is applied. Proves the transform is pure.
    static let identityProfile = FontSizeCalibrationProfile(
        txt: 1.0, md: 1.0, epub: 1.0
    )

    // MARK: - Anchor Identity

    @Test func anchorTargetIsIdentity() {
        let calibrator = FontSizeCalibrator()
        #expect(calibrator.calibratedSize(forUnified: 24, target: .txt) == 24)
    }

    @Test func identityProfileIsIdentityForEveryTarget() {
        let calibrator = FontSizeCalibrator(profile: Self.identityProfile)
        for target in CalibrationTarget.allCases {
            #expect(calibrator.calibratedSize(forUnified: 24, target: target) == 24)
            #expect(calibrator.calibratedSize(forUnified: 40, target: target) == 40)
        }
    }

    // MARK: - Multiplier Application

    /// The legal clamp band for a target, used to compute expected values.
    /// Every target shares `12...64`.
    private static func clampBand(for target: CalibrationTarget) -> (CGFloat, CGFloat) {
        switch target {
        case .txt, .md, .epub: return (12, 64)
        }
    }

    @Test(arguments: CalibrationTarget.allCases)
    func calibratedSizeAppliesMultiplier(_ target: CalibrationTarget) {
        let profile = FontSizeCalibrationProfile(txt: 1.0, md: 1.5, epub: 1.5)
        let calibrator = FontSizeCalibrator(profile: profile)
        let unified: CGFloat = 24
        // 24 * multiplier, then clamped to the TARGET'S OWN band. Computed
        // with the same CGFloat arithmetic the calibrator uses so the
        // comparison is bit-exact.
        let scaled: CGFloat = unified * CGFloat(profile.multiplier(for: target))
        let (lo, hi) = Self.clampBand(for: target)
        let expected: CGFloat = min(max(scaled, lo), hi)
        let actual: CGFloat = calibrator.calibratedSize(forUnified: unified, target: target)
        #expect(actual == expected)
    }

    @Test func standardProfileMatchesMultiplierAtReferenceSize() {
        let calibrator = FontSizeCalibrator()
        for target in CalibrationTarget.allCases {
            let mult = FontSizeCalibrationProfile.standard.multiplier(for: target)
            let scaled: CGFloat = CGFloat(24) * CGFloat(mult)
            let (lo, hi) = Self.clampBand(for: target)
            let expected: CGFloat = min(max(scaled, lo), hi)
            let actual: CGFloat = calibrator.calibratedSize(forUnified: 24, target: target)
            #expect(actual == expected)
        }
    }

    // MARK: - Lower-Bound Clamp (TXT/MD/EPUB → 12)

    @Test func calibratedSizeNeverDropsBelowTextMinimum() {
        // Probe profile with a multiplier well below 1.0.
        let profile = FontSizeCalibrationProfile(txt: 1.0, md: 0.1, epub: 0.1)
        let calibrator = FontSizeCalibrator(profile: profile)
        // unified 12 * 0.1 = 1.2 — must clamp UP to 12.
        #expect(calibrator.calibratedSize(forUnified: 12, target: .epub) == 12)
        #expect(calibrator.calibratedSize(forUnified: 12, target: .md) == 12)
    }

    // MARK: - Upper-Bound Clamp (TXT/MD/EPUB → 64)

    @Test func calibratedSizeNeverExceedsTextMaximum() {
        // Probe profile with a multiplier well above 1.0.
        let profile = FontSizeCalibrationProfile(txt: 1.0, md: 5.0, epub: 5.0)
        let calibrator = FontSizeCalibrator(profile: profile)
        // unified 64 * 5.0 = 320 — must clamp DOWN to 64.
        #expect(calibrator.calibratedSize(forUnified: 64, target: .epub) == 64)
        #expect(calibrator.calibratedSize(forUnified: 64, target: .md) == 64)
    }

    /// The clamp is unconditional — it does not trust the multiplier. An
    /// extreme injected multiplier still clamps to the target band.
    @Test func clampIsUnconditionalForExtremeMultiplier() {
        let profile = FontSizeCalibrationProfile(txt: 1.0, md: 1.0, epub: 1.0)
        let calibrator = FontSizeCalibrator(profile: profile)
        // Even with identity profile, an out-of-range unified value clamps.
        #expect(calibrator.calibratedSize(forUnified: 1000, target: .txt) == 64)
        #expect(calibrator.calibratedSize(forUnified: 1, target: .txt) == 12)
        #expect(calibrator.calibratedSize(forUnified: -50, target: .epub) == 12)
    }

    // MARK: - Non-Finite Safety

    /// A `NaN` multiplier produces a non-finite scaled product; the
    /// calibrator must NEVER hand a `NaN` size to a renderer. It falls back
    /// to the band's lower bound.
    @Test(arguments: CalibrationTarget.allCases)
    func nanMultiplierFallsBackToTargetLowerBound(_ target: CalibrationTarget) {
        let profile = FontSizeCalibrationProfile(
            txt: .nan, md: .nan, epub: .nan
        )
        let calibrator = FontSizeCalibrator(profile: profile)
        let result = calibrator.calibratedSize(forUnified: 24, target: target)
        #expect(result.isFinite)
        #expect(result == 12)
    }

    /// A `+infinity` multiplier likewise falls back to the lower bound, not
    /// an infinite (or clamped-from-infinite) value.
    @Test func positiveInfinityMultiplierFallsBackToLowerBound() {
        let profile = FontSizeCalibrationProfile(
            txt: 1.0, md: .infinity, epub: .infinity
        )
        let calibrator = FontSizeCalibrator(profile: profile)
        #expect(calibrator.calibratedSize(forUnified: 24, target: .md) == 12)
        #expect(calibrator.calibratedSize(forUnified: 24, target: .epub) == 12)
        // The anchor (.txt, finite 1.0) is unaffected.
        #expect(calibrator.calibratedSize(forUnified: 24, target: .txt) == 24)
    }

    /// A `-infinity` multiplier falls back to the lower bound too.
    @Test func negativeInfinityMultiplierFallsBackToLowerBound() {
        let profile = FontSizeCalibrationProfile(
            txt: 1.0, md: -.infinity, epub: -.infinity
        )
        let calibrator = FontSizeCalibrator(profile: profile)
        #expect(calibrator.calibratedSize(forUnified: 24, target: .epub) == 12)
    }

    /// A non-finite `unified` input (not just a non-finite multiplier) is
    /// also handled — the product is non-finite, so the fallback applies.
    @Test func nonFiniteUnifiedInputFallsBackToLowerBound() {
        let calibrator = FontSizeCalibrator(profile: Self.identityProfile)
        #expect(calibrator.calibratedSize(forUnified: .nan, target: .txt) == 12)
        #expect(calibrator.calibratedSize(forUnified: .infinity, target: .epub) == 12)
    }

    // MARK: - Boundary Values

    @Test func boundaryUnifiedValuesFlowThrough() {
        let calibrator = FontSizeCalibrator(profile: Self.identityProfile)
        #expect(calibrator.calibratedSize(forUnified: 12, target: .txt) == 12)
        #expect(calibrator.calibratedSize(forUnified: 64, target: .txt) == 64)
    }

    // MARK: - Cross-Format Consistency (the property the feature delivers)

    /// At a single unified value, every target's rendered ratio
    /// (calibratedSize / unified) sits within a documented tolerance band of
    /// the TXT anchor (1.0). This is the consistency property asserted at the
    /// value layer.
    @Test func crossFormatRatiosAreConsistentAtReferenceSize() {
        let calibrator = FontSizeCalibrator()
        let unified: CGFloat = 24
        let txtRatio = calibrator.calibratedSize(forUnified: unified, target: .txt) / unified
        #expect(txtRatio == 1.0)
        // Tolerance: shipped multipliers are within +/- 25% of the anchor.
        let tolerance = 0.25
        for target in CalibrationTarget.allCases {
            let ratio = calibrator.calibratedSize(forUnified: unified, target: target) / unified
            #expect(abs(ratio - txtRatio) <= tolerance)
        }
    }

    // MARK: - Default Init

    @Test func defaultInitUsesStandardProfile() {
        let calibrator = FontSizeCalibrator()
        #expect(calibrator.profile == FontSizeCalibrationProfile.standard)
    }
}
