import Testing
import Foundation
@testable import Shpindle

@Suite("ReaderMarginInfo") @MainActor struct ReaderMarginInfoTests {
    private func makeStore() -> ReaderSettingsStore {
        ReaderSettingsStore(defaults: UserDefaults(suiteName: "RMI-\(UUID().uuidString)")!)
    }

    @Test func stalePullPreservesExistingInset() {
        let result = ReadiumReaderCoordinator.decodePulledLineFit(
            [21, 18, 600, "/book/a.xhtml"], urlPath: "/book/a.xhtml",
            expectedHref: "b.xhtml", readingOrder: ["a.xhtml", "b.xhtml"]
        ) { _ in 7 }
        #expect(result == .stale)
        #expect(result.replacementInset == nil)
    }

    @Test func replacedWebResourcePreservesExistingInset() {
        let result = ReadiumReaderCoordinator.decodePulledLineFit(
            [21, 18, 600, "/book/a.xhtml"], urlPath: "/book/b.xhtml",
            expectedHref: "a.xhtml", readingOrder: ["a.xhtml", "b.xhtml"]
        ) { _ in 7 }
        #expect(result == .stale)
        #expect(result.replacementInset == nil)
    }

    @Test func unusableMetricsFromCurrentResourceClearInset() {
        let result = ReadiumReaderCoordinator.decodePulledLineFit(
            [NSNull(), NSNull(), 600, "/book/a.xhtml"], urlPath: "/book/a.xhtml",
            expectedHref: "a.xhtml", readingOrder: ["a.xhtml"]
        ) { _ in 7 }
        #expect(result == .unusable)
        #expect(result.replacementInset == 0)
    }

    @Test(arguments: [
        (3.0, 3.0, 6.0, 6.0, false),
        (3.0001, 3.0, 6.0001, 6.0, false),
        (0.0, 3.0, 0.0, 6.0, true),
        (3.0, 3.0, 6.0, 6.5, true)
    ] as [(CGFloat, CGFloat, CGFloat, CGFloat, Bool)])
    func refitOnlyWhenTheMeasuredFitOrEffectiveInsetDiffers(
        measured: CGFloat, applied: CGFloat, expectedInset: CGFloat, appliedInset: CGFloat, needsUpdate: Bool
    ) {
        #expect(ReadiumReaderCoordinator.needsLineFitUpdate(
            measured: measured, applied: applied, expectedInset: expectedInset, appliedInset: appliedInset
        ) == needsUpdate)
    }

    @Test func openRefitRejectsAPullFromBeforeTheViewportChanged() {
        let result = ReadiumReaderCoordinator.decodePulledLineFit(
            [21, 18, 600, "/book/a.xhtml"], urlPath: "/book/a.xhtml",
            expectedHref: "a.xhtml", readingOrder: ["a.xhtml"], expectedHeight: 605
        ) { _ in 7 }
        #expect(result == .stale)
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

    @Test(arguments: [(0.0, "0%"), (0.004, "0%"), (0.005, "0%"), (0.426, "42%"), (0.996, "99%"), (1.0, "100%"),
                      (-0.5, "0%"), (1.7, "100%"), (Double.nan, "0%")])
    func percentFormatting(input: Double, expected: String) {
        #expect(ReaderMarginInfo.percentText(input) == expected)
    }

    @Test func scrubberAdjustStepsOnePageOrOnePercent() {
        #expect(abs(ReaderScrubber.adjustedProgress(0.5, steps: 11, forward: true) - 0.6) < 1e-9)
        #expect(ReaderScrubber.adjustedProgress(0, steps: 11, forward: false) == 0)
        #expect(ReaderScrubber.adjustedProgress(1, steps: nil, forward: true) == 1)
        #expect(abs(ReaderScrubber.adjustedProgress(0.5, steps: nil, forward: true) - 0.51) < 1e-9)
    }

    @Test func percentReadoutIsLoadingUntilLocationKnown() {
        #expect(ReaderMarginInfo.percentReadout(0, hasLocation: false) == ReaderMarginInfo.loadingText)
        #expect(ReaderMarginInfo.loadingText == "Loading\u{2026}")
        #expect(ReaderMarginInfo.loadingAccessibilityText == "Loading")
        // A genuine 0% at the start of a loaded book still reads 0%.
        #expect(ReaderMarginInfo.percentReadout(0, hasLocation: true) == "0%")
        #expect(ReaderMarginInfo.percentReadout(0.43, hasLocation: true) == "43%")
    }

    @Test func clockFormatsInGivenLocaleAndZone() {
        let date = Date(timeIntervalSince1970: 0) // 00:00 UTC
        let text = ReaderMarginInfo.timeText(
            date, locale: Locale(identifier: "en_US"), timeZone: TimeZone(identifier: "UTC")!)
        #expect(text.contains("12:00"))
    }

    @Test(arguments: [(0, 32), (20, 32), (24, 32), (59, 67), (62, 70)] as [(CGFloat, CGFloat)])
    func pageTopInsetIsSafeAreaPlusReadingMargin(safeTop: CGFloat, expected: CGFloat) {
        #expect(ReaderMarginInfo.pageTopInset(safeTop: safeTop) == expected)
    }

    @Test(arguments: [0.0, 21, 34])
    func readoutFitsBetweenSafeAreaAndPage(safe: Double) {
        let pad = ReaderMarginInfo.readoutBottomPadding(safeBottom: safe)
        #expect(pad >= safe)
        // The page ends `pageBottomMargin` above the safe area.
        #expect(pad + ReaderMarginInfo.labelHeight <= safe + ReaderMarginInfo.pageBottomMargin)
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

    /// Task 0060: WebKit's page is a whole number of points tall, so the web
    /// view must be too, and never taller than the space it has.
    @Test(arguments: [1.0, 2.0, 3.0])
    func pagedWebViewIsAWholeNumberOfPointsAndKeepsEveryLine(scale: Double) {
        let heights = [746.0, 747.0, 752.0, 752 + 1.0 / 3, 752 + 2.0 / 3, 741.5, 330.0, 1210.0]
        for height in heights {
            for fontSize in stride(from: 12.0, through: 40.0, by: 1) {
                for leading in [1.2, 1.4, 1.5, 1.6, 2.0] {
                    let pitch = fontSize * leading
                    let extra = ReaderMarginInfo.lineFitExtra(
                        viewportHeight: height, pitch: pitch, scale: scale)
                    let inset = ReaderMarginInfo.pagedBottomInset(viewportHeight: height, extra: extra)
                    let webView = height - inset
                    #expect(inset >= 0 && abs(webView - webView.rounded()) < 1e-9)
                    #expect(inset < pitch + 1)
                    let lines = (height / pitch).rounded(.down) * pitch
                    if height.rounded(.down) >= lines { #expect(webView >= lines - 0.001) }
                }
            }
        }
    }

    /// The reported case: a third of a point left over from the line fit.
    @Test func pagedInsetDropsThePixelFraction() {
        let inset = ReaderMarginInfo.pagedBottomInset(viewportHeight: 752, extra: 8.0 / 3)
        #expect(inset == 5)
        #expect(ReaderMarginInfo.pagedBottomInset(viewportHeight: 0, extra: 3) == 6)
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
