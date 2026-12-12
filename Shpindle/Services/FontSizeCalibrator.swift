// Purpose: Pure, stateless mapper that converts the stored unified font-size
// value into a per-renderer concrete value. Feature #70.
//
// Key decisions:
// - No actor isolation, no I/O — a plain Sendable struct. The instance
//   carries the FontSizeCalibrationProfile so tests can inject a probe
//   profile; production code uses the default `.standard` profile.
// - calibratedSize re-clamps the result to the target renderer's own legal
//   range, so a calibrated value can never exceed what the renderer accepts.
//   The clamp is unconditional — it does not trust the multiplier.
// - The clamp ranges are sourced from the EXISTING renderer limits, not
//   invented here: every target uses TypographySettings.fontSizeRange (12...64).
//
// @coordinates-with: FontSizeCalibration.swift, ReaderSettingsStore.swift,
//   EPUBReaderContainerView.swift

import Foundation

/// Converts a unified font-size value into a per-renderer concrete value.
struct FontSizeCalibrator: Sendable {

    /// Lower clamp for the text-reflow renderers (TXT/MD/EPUB). Sourced from
    /// `TypographySettings.fontSizeRange.lowerBound`.
    static let textMinimum: CGFloat = 12

    /// Upper clamp for the text-reflow renderers (TXT/MD/EPUB). Sourced from
    /// `TypographySettings.fontSizeRange.upperBound`.
    static let textMaximum: CGFloat = 64

    /// The per-target multiplier set this calibrator applies.
    let profile: FontSizeCalibrationProfile

    init(profile: FontSizeCalibrationProfile = .standard) {
        self.profile = profile
    }

    /// Map the stored unified font-size value to a target's concrete value.
    ///
    /// The result is re-clamped to the target's own legal range so a
    /// calibrated value can never exceed what the renderer accepts (`12...64`).
    ///
    /// Non-finite safety: if `unified` or the configured multiplier is `NaN`
    /// or infinite, the scaled product is non-finite and `Swift.min`/`max`
    /// cannot clamp it deterministically. In that case the method falls back
    /// to the band's lower bound — a readable, in-range value — so the
    /// calibrator NEVER hands a `NaN`/infinite size to a renderer.
    func calibratedSize(
        forUnified unified: CGFloat,
        target: CalibrationTarget
    ) -> CGFloat {
        let lower = Self.textMinimum
        let upper = Self.textMaximum
        let scaled = unified * CGFloat(profile.multiplier(for: target))
        guard scaled.isFinite else { return lower }
        return Self.clamp(scaled, lower: lower, upper: upper)
    }

    // MARK: - Private

    private static func clamp(
        _ value: CGFloat,
        lower: CGFloat,
        upper: CGFloat
    ) -> CGFloat {
        min(max(value, lower), upper)
    }
}
