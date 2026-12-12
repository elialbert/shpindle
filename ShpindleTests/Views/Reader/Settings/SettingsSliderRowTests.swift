// Purpose: Tests for `SettingsSliderRow` — feature #66 WI-1. The custom
// accent-track slider that replaces the native `Slider` in
// `ReaderSettingsPanel`'s font-size and line-spacing sections, matching
// the design bundle's `SliderRow` (`shpindle-panels.jsx`).
//
// SwiftUI body rendering is not pixel-tested. The contract under test is
// the slider's pure value math — `progress(for:)`, `quantize(_:)`, and the
// drag-fraction → value mapping — exercised against the real
// `TypographySettings.fontSizeRange` / `lineSpacingRange`, plus the
// `Binding<CGFloat>` round-trip and the `Glyph` leading/trailing model.
//
// @coordinates-with: Shpindle/Views/Reader/Settings/SettingsSliderRow.swift,
//   Shpindle/Models/TypographySettings.swift

import Testing
import SwiftUI
import Foundation
@testable import Shpindle

@Suite("SettingsSliderRow (Feature #66 WI-1)")
struct SettingsSliderRowTests {

    @Test(arguments: [
        (CGPoint(x: 10, y: 2), true), (CGPoint(x: -12, y: 4), true),
        (CGPoint(x: 1, y: -10), false), (CGPoint(x: 4, y: 12), false),
        (CGPoint(x: 8, y: 8), false), (CGPoint.zero, false),
        // Below the slop the direction is undecided, so the list keeps the touch.
        (CGPoint(x: 6, y: 1), false), (CGPoint(x: 7.9, y: 0), false),
        (CGPoint(x: 8, y: 0), true), (CGPoint(x: -9, y: 8), true),
        // Slow diagonal drifts that are mostly vertical stay with the list.
        (CGPoint(x: 9, y: 14), false),
    ])
    func directionAfterPanSlop(_ movement: CGPoint, _ horizontal: Bool) {
        #expect(SettingsSliderRow.isHorizontalDrag(movement) == horizontal)
    }

    @Test(arguments: [
        (0.10, CGPoint(x: 100, y: 24), true),
        (0.35, CGPoint(x: 130, y: 24), true),
        (0.36, CGPoint(x: 100, y: 24), false),
        (0.10, CGPoint(x: 145, y: 24), false),
    ])
    func secondTapMustBeSoonAndNear(_ delay: TimeInterval, _ location: CGPoint, _ pairs: Bool) {
        let first = SettingsSliderRow.TrackTap(time: 0, location: CGPoint(x: 100, y: 24))
        let second = SettingsSliderRow.TrackTap(time: delay, location: location)
        #expect(SettingsSliderRow.isSecondTap(second, after: first) == pairs)
    }

    @Test func firstTapIsNotADoubleTap() {
        let tap = SettingsSliderRow.TrackTap(time: 10, location: .zero)
        #expect(!SettingsSliderRow.isSecondTap(tap, after: nil))
    }

    // MARK: - progress(for:)

    /// `progress` maps a value in range onto a 0...1 track fraction.
    @Test func progress_mapsValueToTrackFraction() {
        let range: ClosedRange<CGFloat> = 12...64
        #expect(SettingsSliderRow.progress(for: 12, in: range) == 0)
        #expect(SettingsSliderRow.progress(for: 64, in: range) == 1)
        #expect(abs(SettingsSliderRow.progress(for: 38, in: range) - 0.5) < 0.0001)
    }

    /// A value below / above the range still clamps the fraction to 0...1
    /// so the thumb never escapes the track.
    @Test func progress_clampsOutOfRangeValues() {
        let range: ClosedRange<CGFloat> = 1.0...2.0
        #expect(SettingsSliderRow.progress(for: 0.5, in: range) == 0)
        #expect(SettingsSliderRow.progress(for: 9.0, in: range) == 1)
    }

    /// A degenerate (single-point) range never divides by zero — it pins
    /// the fraction to 0.
    @Test func progress_handlesDegenerateRange() {
        let range: ClosedRange<CGFloat> = 18...18
        #expect(SettingsSliderRow.progress(for: 18, in: range) == 0)
    }

    // MARK: - quantize(_:)

    /// `quantize` snaps an arbitrary value to the nearest step within the
    /// range — the font-size case (step 1 over 12...64).
    @Test func quantize_snapsToFontSizeStep() {
        let range = TypographySettings.fontSizeRange
        #expect(SettingsSliderRow.quantize(18.4, in: range, step: 1) == 18)
        #expect(SettingsSliderRow.quantize(18.6, in: range, step: 1) == 19)
        #expect(SettingsSliderRow.quantize(20.0, in: range, step: 1) == 20)
    }

    /// The line-spacing case — step 0.1 over 1.0...2.0 — snaps fractional
    /// drag positions to the nearest tenth.
    @Test func quantize_snapsToLineSpacingStep() {
        let range = TypographySettings.lineSpacingRange
        #expect(abs(SettingsSliderRow.quantize(1.43, in: range, step: 0.1) - 1.4) < 0.0001)
        #expect(abs(SettingsSliderRow.quantize(1.47, in: range, step: 0.1) - 1.5) < 0.0001)
    }

    /// Quantization clamps to the range bounds — a value past the max
    /// snaps to the max, not beyond.
    @Test func quantize_clampsToRangeBounds() {
        let range = TypographySettings.fontSizeRange
        #expect(SettingsSliderRow.quantize(100, in: range, step: 1) == 64)
        #expect(SettingsSliderRow.quantize(-5, in: range, step: 1) == 12)
    }

    // MARK: - value(atFraction:)

    /// A drag fraction maps back to a quantized value — the inverse of
    /// `progress`. Fraction 0 → range min, 1 → range max.
    @Test func valueAtFraction_mapsTrackPositionToValue() {
        let range = TypographySettings.fontSizeRange
        #expect(SettingsSliderRow.value(atFraction: 0, in: range, step: 1) == 12)
        #expect(SettingsSliderRow.value(atFraction: 1, in: range, step: 1) == 64)
        #expect(SettingsSliderRow.value(atFraction: 0.5, in: range, step: 1) == 38)
    }

    /// A fraction outside 0...1 (an over-drag past the track edge) still
    /// resolves to an in-range, quantized value.
    @Test func valueAtFraction_clampsOverDrag() {
        let range = TypographySettings.lineSpacingRange
        #expect(SettingsSliderRow.value(atFraction: -0.3, in: range, step: 0.1) == range.lowerBound)
        #expect(SettingsSliderRow.value(atFraction: 1.7, in: range, step: 0.1) == range.upperBound)
    }

    // MARK: - Binding round-trip

    /// The slider drives its `Binding<CGFloat>` — a quantized drag result
    /// written through `value(atFraction:)` round-trips into the binding.
    @Test func binding_roundTripsThroughTypographyFontSize() {
        var typography = TypographySettings()
        let binding = Binding<CGFloat>(
            get: { typography.fontSize },
            set: { typography.fontSize = $0 }
        )
        let newValue = SettingsSliderRow.value(
            atFraction: 0.5, in: TypographySettings.fontSizeRange, step: 1
        )
        binding.wrappedValue = newValue
        #expect(typography.fontSize == 38)
    }

    /// Writing through the binding respects `TypographySettings`'
    /// own clamping — an out-of-range write lands clamped, never invalid.
    @Test func binding_respectsTypographyClamping() {
        var typography = TypographySettings()
        let binding = Binding<CGFloat>(
            get: { typography.lineSpacing },
            set: { typography.lineSpacing = $0 }
        )
        binding.wrappedValue = 9.0
        #expect(typography.lineSpacing == TypographySettings.lineSpacingRange.upperBound)
    }

    // MARK: - Glyph model

    /// The leading/trailing `Glyph` cases cover the design's slider
    /// affordances: the `Aa` size letters and the SF Symbol icons.
    @Test func glyph_exposesDesignAffordances() {
        let small = SettingsSliderRow.Glyph.text("A", size: 13)
        let large = SettingsSliderRow.Glyph.text("A", size: 22)
        let icon = SettingsSliderRow.Glyph.symbol("text.alignleft")
        #expect(small != large)
        #expect(small != icon)
    }

    // MARK: - Construction

    /// The `CGFloat`-native initializer accepts the real typography
    /// bindings, ranges, and steps without a `Double` round-trip
    /// (round-1 audit finding 3).
    @Test @MainActor func init_acceptsCGFloatTypographyBindings() {
        let store = ReaderSettingsStore(defaults: Self.isolatedDefaults())
        let row = SettingsSliderRow(
            value: Binding(
                get: { store.typography.fontSize },
                set: { store.typography.fontSize = $0 }
            ),
            range: TypographySettings.fontSizeRange,
            step: 1,
            leading: .text("A", size: 13),
            trailing: .text("A", size: 22),
            accessibilityLabel: "Font size"
        )
        #expect(row.accessibilityLabel == "Font size")
        #expect(row.range == TypographySettings.fontSizeRange)
        #expect(row.step == 1)
    }

    // MARK: - Full-row hit geometry (Gate-4 round-1 Medium fix)

    /// The track width subtracts both paddings, both glyph columns, and
    /// both inter-column gaps from the full row width.
    @Test func trackWidth_subtractsPaddingAndGlyphColumns() {
        // 2*14 padding + 24 + 28 glyphs + 2*12 gaps = 104 consumed.
        #expect(SettingsSliderRow.trackWidth(forRowWidth: 304) == 200)
        #expect(SettingsSliderRow.trackWidth(forRowWidth: 104) == 0)
    }

    /// A row narrower than the chrome never yields a negative track
    /// width — it pins to zero.
    @Test func trackWidth_neverNegativeForTooNarrowRow() {
        #expect(SettingsSliderRow.trackWidth(forRowWidth: 40) == 0)
        #expect(SettingsSliderRow.trackWidth(forRowWidth: 0) == 0)
    }

    /// The track origin is left padding + leading glyph + one gap.
    @Test func trackOriginX_isPaddingPlusLeadingGlyphPlusGap() {
        // 14 padding + 24 leading glyph + 12 gap = 50.
        #expect(SettingsSliderRow.trackOriginX == 50)
    }

    /// A touch in the FULL ROW maps to a track fraction — the whole
    /// 44 pt row is a live hit target, not just the 24 pt track
    /// (Gate-4 round-1 Medium finding). Row width 304 → track 200 wide,
    /// origin at x=50.
    @Test func trackFraction_mapsFullRowTouchToTrackFraction() {
        // x = trackOriginX → fraction 0 (left track edge).
        #expect(SettingsSliderRow.trackFraction(forRowX: 50, rowWidth: 304) == 0)
        // x = trackOriginX + trackWidth → fraction 1 (right track edge).
        #expect(SettingsSliderRow.trackFraction(forRowX: 250, rowWidth: 304) == 1)
        // x = track midpoint → fraction 0.5.
        #expect(abs(SettingsSliderRow.trackFraction(forRowX: 150, rowWidth: 304) - 0.5) < 0.0001)
    }

    /// A touch landing in the leading-glyph zone (left of the track)
    /// clamps to fraction 0; a touch in the trailing-glyph zone clamps
    /// to 1 — so a tap anywhere on the row produces an in-range value.
    @Test func trackFraction_clampsGlyphZoneTouchesToTrackEdges() {
        // x in the leading glyph / left padding (< trackOriginX) → 0.
        #expect(SettingsSliderRow.trackFraction(forRowX: 10, rowWidth: 304) == 0)
        #expect(SettingsSliderRow.trackFraction(forRowX: 0, rowWidth: 304) == 0)
        // x in the trailing glyph / right padding (> track end) → 1.
        #expect(SettingsSliderRow.trackFraction(forRowX: 300, rowWidth: 304) == 1)
    }

    /// A full-row touch resolves through `value(atFraction:)` to a
    /// quantized in-range value — the end-to-end drag path.
    @Test func trackFraction_endToEndResolvesQuantizedValue() {
        let range = TypographySettings.fontSizeRange
        let fraction = SettingsSliderRow.trackFraction(forRowX: 150, rowWidth: 304)
        let value = SettingsSliderRow.value(atFraction: fraction, in: range, step: 1)
        #expect(value == 38) // midpoint of 12...64
    }

    // MARK: - Stepped stops mode (Task 0020)

    @Test func progressInStops_mapsEveryStopEvenlyAcrossTrack() {
        let stops = TypographySettings.fontSizeStops
        let intervals = CGFloat(stops.count - 1)
        for (index, stop) in stops.enumerated() {
            let expected = CGFloat(index) / intervals
            let actual = SettingsSliderRow.progress(for: stop, inStops: stops)
            #expect(abs(actual - expected) < 0.0001)
        }
    }

    @Test func progressInStops_interpolatesLegacyInBetweenValuesAndClampsBounds() {
        let stops: [CGFloat] = [14, 16, 18, 22]
        // 19 is 1/4 of the way from 18 (index 2) to 22 (index 3): (2 + 0.25) / 3 = 0.75.
        #expect(abs(SettingsSliderRow.progress(for: 19, inStops: stops) - 0.75) < 0.0001)
        // Out-of-bounds values clamp without escaping the track.
        #expect(SettingsSliderRow.progress(for: 10, inStops: stops) == 0)
        #expect(SettingsSliderRow.progress(for: 64, inStops: stops) == 1)
        // Degenerate stops never divide by zero.
        #expect(SettingsSliderRow.progress(for: 17, inStops: []) == 0)
        #expect(SettingsSliderRow.progress(for: 17, inStops: [17]) == 0)
    }

    @Test func valueAtFractionInStops_snapsToNearestDiscreteStop() {
        let stops = TypographySettings.fontSizeStops
        #expect(SettingsSliderRow.value(atFraction: 0, inStops: stops) == stops.first)
        #expect(SettingsSliderRow.value(atFraction: 1, inStops: stops) == stops.last)
        #expect(SettingsSliderRow.value(atFraction: -0.5, inStops: stops) == stops.first)
        #expect(SettingsSliderRow.value(atFraction: 1.5, inStops: stops) == stops.last)
        // Index 3 of 10 stops is the default 17pt (fraction 3/9 = 1/3).
        #expect(SettingsSliderRow.value(atFraction: 3.0 / 9.0, inStops: stops) == 17)
        // Slightly off-center still snaps cleanly to the same stop (no jitter).
        #expect(SettingsSliderRow.value(atFraction: 3.2 / 9.0, inStops: stops) == 17)
        #expect(SettingsSliderRow.value(atFraction: 3.6 / 9.0, inStops: stops) == 18)
    }

    @Test func nearestStopIndex_resolvesExactInBetweenAndOutOfRangeValues() {
        let stops = TypographySettings.fontSizeStops
        #expect(SettingsSliderRow.nearestStopIndex(for: 17, inStops: stops) == 3)
        #expect(SettingsSliderRow.nearestStopIndex(for: 10, inStops: stops) == 0)
        #expect(SettingsSliderRow.nearestStopIndex(for: 64, inStops: stops) == stops.count - 1)
        #expect(SettingsSliderRow.nearestStopIndex(for: 23, inStops: stops) == 6) // 22 is closer than 25
    }

    @Test @MainActor func initWithStops_storesSortedStopsAndDerivedRange() {
        let store = ReaderSettingsStore(defaults: Self.isolatedDefaults())
        let row = SettingsSliderRow(
            value: Binding(
                get: { store.typography.fontSize },
                set: { store.typography.fontSize = $0 }
            ),
            stops: TypographySettings.fontSizeStops,
            leading: .text("Aa", size: 12),
            trailing: .text("Aa", size: 22),
            accessibilityLabel: "Font size"
        )
        #expect(row.stops == TypographySettings.fontSizeStops)
        #expect(row.range == 14...32)
    }

    // MARK: - Helpers

    private static func isolatedDefaults() -> UserDefaults {
        let suite = "SettingsSliderRowTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }
}
