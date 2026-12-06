import Testing
import Foundation
@testable import vreader

@Suite("ReaderMarginInfo") @MainActor struct ReaderMarginInfoTests {
    private func makeStore() -> ReaderSettingsStore {
        ReaderSettingsStore(defaults: UserDefaults(suiteName: "RMI-\(UUID().uuidString)")!)
    }

    @Test func bothItemsDefaultOn() {
        let s = makeStore()
        #expect(s.showMarginPercent)
        #expect(s.showMarginClock)
    }

    @Test func togglesPersist() {
        let name = "RMI-persist-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        let s = ReaderSettingsStore(defaults: d)
        s.showMarginPercent = false
        s.showMarginClock = false
        let reloaded = ReaderSettingsStore(defaults: d)
        #expect(!reloaded.showMarginPercent)
        #expect(!reloaded.showMarginClock)
    }

    @Test(arguments: [(0.0, "0%"), (0.004, "0%"), (0.005, "1%"), (0.426, "43%"), (1.0, "100%"),
                      (-0.5, "0%"), (1.7, "100%"), (Double.nan, "0%")])
    func percentFormatting(input: Double, expected: String) {
        #expect(ReaderMarginInfo.percentText(input) == expected)
    }

    @Test func clockFormatsInGivenLocaleAndZone() {
        let date = Date(timeIntervalSince1970: 0) // 00:00 UTC
        let text = ReaderMarginInfo.timeText(
            date, locale: Locale(identifier: "en_US"), timeZone: TimeZone(identifier: "UTC")!)
        #expect(text.contains("12:00"))
    }

    @Test func insetsFollowNavigatorByVerticalSizeClass() {
        let c = ReaderMarginInfo.contentInsets(isCompactHeight: true, safeTop: 0, safeBottom: 21)
        #expect(c.top == 34 && c.bottom == 35)  // 21 + label 14 > 34
        let r = ReaderMarginInfo.contentInsets(isCompactHeight: false, safeTop: 0, safeBottom: 0)
        #expect(r.top == 62 && r.bottom == 62)
    }

    @Test func insetsRaisedBySafeArea() {
        let r = ReaderMarginInfo.contentInsets(isCompactHeight: false, safeTop: 70, safeBottom: 80)
        #expect(r.top == 70 && r.bottom == 94)
    }

    @Test(arguments: [true, false], [0.0, 21, 34, 59, 62, 80, 100])
    func readoutStaysAboveHomeIndicator(compact: Bool, safe: Double) {
        let i = ReaderMarginInfo.contentInsets(isCompactHeight: compact, safeTop: safe, safeBottom: safe)
        let pad = ReaderMarginInfo.readoutBottomPadding(contentBottom: i.bottom, safeBottom: safe)
        #expect(pad >= safe)
        #expect(pad >= 0)
        // The label always fits inside the bottom margin, clear of the safe area.
        #expect(i.bottom >= safe + ReaderMarginInfo.labelHeight)
        #expect(pad + ReaderMarginInfo.labelHeight <= i.bottom)
    }

    @Test func readoutPaddingWhenMarginEqualsSafeArea() {
        #expect(ReaderMarginInfo.readoutBottomPadding(contentBottom: 48, safeBottom: 34) == 34)
    }

    @Test func readoutTextJoinsClockAndPercent() {
        #expect(ReaderMarginInfo.readoutText(clock: "9:41 AM", percent: "43%") == "9:41 AM \u{B7} 43%")
        #expect(ReaderMarginInfo.readoutText(clock: "9:41 AM", percent: nil) == "9:41 AM")
        #expect(ReaderMarginInfo.readoutText(clock: nil, percent: "43%") == "43%")
        #expect(ReaderMarginInfo.readoutText(clock: nil, percent: nil) == nil)
    }

    @Test func lineFitSplitsTheLeftoverLine() {
        // 742pt page, 21pt pitch: 35 lines = 735, leftover 7 -> 3.5 per side
        // (representable at 2x; at 1x it floors to 3).
        let e = ReaderMarginInfo.lineFitExtra(viewportHeight: 742, pitch: 21, scale: 2)
        #expect(ReaderMarginInfo.lineFitExtra(viewportHeight: 742, pitch: 21) == 3)
        #expect(e == 3.5)
        #expect((742 - 2 * e).truncatingRemainder(dividingBy: 21) == 0)
    }

    @Test func lineFitIsZeroWhenAlreadyWholeOrUnusable() {
        #expect(ReaderMarginInfo.lineFitExtra(viewportHeight: 735, pitch: 21) == 0)
        #expect(ReaderMarginInfo.lineFitExtra(viewportHeight: 735, pitch: .nan) == 0)
        #expect(ReaderMarginInfo.lineFitExtra(viewportHeight: 735, pitch: 0) == 0)
        #expect(ReaderMarginInfo.lineFitExtra(viewportHeight: 10, pitch: 21) == 0)
    }

    @Test func lineFitNeverExceedsHalfALine() {
        for h in stride(from: 600.0, to: 900.0, by: 1.7) {
            let e = ReaderMarginInfo.lineFitExtra(viewportHeight: h, pitch: 21.3, scale: 3)
            #expect(e >= 0 && e <= 21.3 / 2)
        }
    }

    @Test func lineFitNeverLosesALineOnFractionalRemainder() {
        // 741.8 / 21 -> 35 lines (735), remainder 6.8; old rounding gave 7 and lost a line.
        for scale in [1.0, 2.0, 3.0] {
            let e = ReaderMarginInfo.lineFitExtra(viewportHeight: 741.8, pitch: 21, scale: scale)
            #expect(741.8 - 2 * e >= 735)
            #expect(abs(e - (6.8 / 2 * scale).rounded(.down) / scale) < 1e-9)
        }
        for h in stride(from: 300.0, to: 1000.0, by: 0.37) {
            let e = ReaderMarginInfo.lineFitExtra(viewportHeight: h, pitch: 21, scale: 3)
            let lines = (h / 21).rounded(.down)
            #expect(h - 2 * e >= lines * 21 - 1e-9)
        }
    }

    @Test func pitchFallsBackToFontSizeThenNil() {
        #expect(ReaderMarginInfo.resolvedPitch(lineHeight: 24, fontSize: 16) == 24)
        #expect(ReaderMarginInfo.resolvedPitch(lineHeight: nil, fontSize: 20) == 24)
        #expect(ReaderMarginInfo.resolvedPitch(lineHeight: .nan, fontSize: 10) == 12)
        #expect(ReaderMarginInfo.resolvedPitch(lineHeight: 0, fontSize: 10) == 12)
        #expect(ReaderMarginInfo.resolvedPitch(lineHeight: nil, fontSize: nil) == nil)
        #expect(ReaderMarginInfo.resolvedPitch(lineHeight: -1, fontSize: .infinity) == nil)
    }

    @Test func decodeMeasurement() {
        let ok = ReaderMarginInfo.decodeLineFitMeasurement([21.0, 16.0, 700.0] as [Any])
        #expect(ok?.pitch == 21 && ok?.height == 700)
        let normal = ReaderMarginInfo.decodeLineFitMeasurement([NSNull(), 20.0, 700.0] as [Any])
        #expect(normal?.pitch == 24)
        #expect(ReaderMarginInfo.decodeLineFitMeasurement([NSNull(), NSNull(), 700.0] as [Any]) == nil)
        #expect(ReaderMarginInfo.decodeLineFitMeasurement([21.0, 16.0, 0.0] as [Any]) == nil)
        #expect(ReaderMarginInfo.decodeLineFitMeasurement([21.0, 16.0] as [Any]) == nil)
        #expect(ReaderMarginInfo.decodeLineFitMeasurement(nil) == nil)
        #expect(ReaderMarginInfo.decodeLineFitMeasurement("x") == nil)
    }
}
