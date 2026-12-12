// Purpose: Tests for FontSizeCalibration value types — CalibrationTarget enum
// exhaustiveness, FontSizeCalibrationProfile field mapping, anchor invariant,
// and Equatable round-trip. Feature #70 WI-1.

import Testing
import Foundation
@testable import Shpindle

@Suite("FontSizeCalibration")
struct FontSizeCalibrationTests {

    // MARK: - CalibrationTarget

    /// PDF is intentionally absent — PDFKit has no text-size input. Guards
    /// the "PDF is not calibratable" decision against accidental extension.
    @Test func calibrationTargetHasExactlyThreeCases() {
        #expect(CalibrationTarget.allCases.count == 2)
        #expect(Set(CalibrationTarget.allCases) == [.txt, .epub])
    }

    @Test func calibrationTargetRawValuesAreStable() {
        #expect(CalibrationTarget.txt.rawValue == "txt")
        #expect(CalibrationTarget.epub.rawValue == "epub")
    }

    // MARK: - Anchor Invariant

    /// TXT/UITextView point is the anchor — its multiplier is 1.0 by
    /// definition, so the calibration system is re-anchored on (not changed
    /// from) the existing TXT appearance.
    @Test func standardProfileTXTMultiplierIsAnchorIdentity() {
        #expect(FontSizeCalibrationProfile.standard.multiplier(for: .txt) == 1.0)
        #expect(FontSizeCalibrationProfile.standard.txt == 1.0)
    }

    // MARK: - multiplier(for:)

    /// The total `switch` in `multiplier(for:)` is compiler-checked for
    /// exhaustiveness; this parameterized test proves each case maps to the
    /// matching stored field.
    @Test(arguments: CalibrationTarget.allCases)
    func multiplierReturnsMatchingField(_ target: CalibrationTarget) {
        let probe = FontSizeCalibrationProfile(txt: 1.1, epub: 3.3)
        let expected: Double
        switch target {
        case .txt: expected = 1.1
        case .epub: expected = 3.3
        }
        #expect(probe.multiplier(for: target) == expected)
    }

    // MARK: - Standard Profile Sanity

    /// All shipped multipliers must be finite and strictly positive — a
    /// zero, negative, or NaN multiplier would produce a nonsense rendered
    /// size.
    @Test(arguments: CalibrationTarget.allCases)
    func standardProfileMultipliersAreFiniteAndPositive(_ target: CalibrationTarget) {
        let value = FontSizeCalibrationProfile.standard.multiplier(for: target)
        #expect(value.isFinite)
        #expect(value > 0)
    }

    // MARK: - Equatable

    @Test func profileEquatableRoundTrips() {
        let a = FontSizeCalibrationProfile(txt: 1.0, epub: 1.12)
        let b = FontSizeCalibrationProfile(txt: 1.0, epub: 1.12)
        #expect(a == b)
    }

    @Test func profileEquatableDistinguishesEveryField() {
        let base = FontSizeCalibrationProfile(txt: 1.0, epub: 1.0)
        #expect(base != FontSizeCalibrationProfile(txt: 2.0, epub: 1.0))
        #expect(base != FontSizeCalibrationProfile(txt: 1.0, epub: 2.0))
    }
}
