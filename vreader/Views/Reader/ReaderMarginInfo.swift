// Purpose: Task 0007 — small low-contrast readouts (time, percent read) drawn in
// the bottom margin while the reader is full screen (chrome hidden).
// Formatting is pure/static for unit tests; the clock ticks once a minute.
//
// @coordinates-with: ReadiumEPUBHost.swift, ReaderSettingsStore.swift

import SwiftUI

enum ReaderMarginInfo {
    /// "43%" for a 0…1 fraction; clamps and treats NaN as 0.
    static func percentText(_ fraction: Double) -> String {
        let clamped = fraction.isNaN ? 0 : min(max(fraction, 0), 1)
        return "\(Int((clamped * 100).rounded()))%"
    }

    /// Short localized time, e.g. "9:41 AM".
    static func timeText(
        _ date: Date, locale: Locale = .current, timeZone: TimeZone = .current
    ) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: timeZone)
        style.locale = locale
        return date.formatted(style)
    }
}

extension ReaderMarginInfo {
    /// Readium's default reflowable content insets (EPUBNavigatorViewController.Configuration
    /// `contentInset`; vreader does not override them): compact vertical size
    /// class 34pt, regular 62pt, each raised to the window safe area.
    static let compactInset: CGFloat = 34
    static let regularInset: CGFloat = 62
    static let labelHeight: CGFloat = 14
    static let labelGap: CGFloat = 4

    /// The top/bottom insets the navigator reserves around the text block.
    static func contentInsets(
        isCompactHeight: Bool, safeTop: CGFloat, safeBottom: CGFloat
    ) -> (top: CGFloat, bottom: CGFloat) {
        let base = isCompactHeight ? compactInset : regularInset
        // The bottom margin always has room for the readout label above the
        // home-indicator safe area, so the label never enters the text block.
        return (max(safeTop, base), max(safeBottom + labelHeight, base))
    }

    /// Padding that seats the bottom readout centred in the bottom margin, but
    /// never lower than the home-indicator safe area. `contentInsets` guarantees
    /// `contentBottom >= safeBottom + labelHeight`, so the label fits inside.
    static func readoutBottomPadding(contentBottom: CGFloat, safeBottom: CGFloat) -> CGFloat {
        let centred = (contentBottom - labelHeight) / 2
        return max(0, safeBottom, centred)
    }

    /// Per-side extra inset that makes the text block's height a whole number of
    /// lines. `viewportHeight` is the page height at the base insets, `pitch`
    /// the body line pitch, `scale` the device pixel scale. Whole-line
    /// pagination otherwise leaves the remainder (under one line) below the last
    /// line; splitting it between top and bottom evens the margins. The share is
    /// floored to a device pixel so 2 * extra never exceeds the remainder (never
    /// costs a line). 0 when the inputs are unusable.
    static func lineFitExtra(
        viewportHeight: CGFloat, pitch: CGFloat, scale: CGFloat = 1
    ) -> CGFloat {
        guard pitch.isFinite, viewportHeight.isFinite, pitch >= 8, viewportHeight > pitch else { return 0 }
        let px = (scale.isFinite && scale >= 1) ? scale : 1
        let remainder = viewportHeight.truncatingRemainder(dividingBy: pitch)
        return (remainder / 2 * px).rounded(.down) / px
    }

    /// Both shares of the whole-line remainder sit below the page.
    static func lineFitBottomInset(for extra: CGFloat) -> CGFloat {
        2 * max(0, extra)
    }

    /// Usable line pitch: the computed line-height, else `fontSize * 1.2` (CSS
    /// `line-height: normal`), else nil.
    static func resolvedPitch(lineHeight: Double?, fontSize: Double?) -> Double? {
        if let lh = lineHeight, lh.isFinite, lh > 0 { return lh }
        if let fs = fontSize, fs.isFinite, fs > 0 { return fs * 1.2 }
        return nil
    }

    /// Decodes the line-fit JS result `[lineHeight|null, fontSize|null, innerHeight]`
    /// into `(pitch, height)`; nil on any malformed value.
    static func decodeLineFitMeasurement(_ value: Any?) -> (pitch: CGFloat, height: CGFloat)? {
        guard let arr = value as? [Any], arr.count == 3,
              let height = (arr[2] as? NSNumber)?.doubleValue, height.isFinite, height > 0,
              let pitch = resolvedPitch(
                lineHeight: (arr[0] as? NSNumber)?.doubleValue,
                fontSize: (arr[1] as? NSNumber)?.doubleValue)
        else { return nil }
        return (CGFloat(pitch), CGFloat(height))
    }

    /// "9:41 AM · 43%", or whichever parts are enabled; nil when neither is.
    static func readoutText(clock: String?, percent: String?) -> String? {
        let parts = [clock, percent].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Bottom-margin readout ("9:41 AM · 43%"), themed with `subColor`. Nothing is
/// drawn in the top margin.
struct ReaderMarginInfoOverlay: View {
    let theme: ReaderThemeV2
    let progress: Double
    let showPercent: Bool
    let showClock: Bool
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        let safe = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow?.safeAreaInsets }.first ?? .zero
        let insets = ReaderMarginInfo.contentInsets(
            isCompactHeight: verticalSizeClass == .compact,
            safeTop: safe.top, safeBottom: safe.bottom)
        return VStack {
            Spacer()
            readout
        }
        // Same margin geometry as the Readium navigator (see `contentInsets`), so
        // the label sits in the bottom margin and never over text in any orientation.
        .padding(.bottom, ReaderMarginInfo.readoutBottomPadding(
            contentBottom: insets.bottom, safeBottom: safe.bottom))
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var readout: some View {
        TimelineView(.everyMinute) { context in
            let text = ReaderMarginInfo.readoutText(
                clock: showClock ? ReaderMarginInfo.timeText(context.date) : nil,
                percent: showPercent ? ReaderMarginInfo.percentText(progress) : nil)
            if let text {
                Text(text)
                    .font(.system(size: 11, weight: .regular).monospacedDigit())
                    .foregroundStyle(Color(theme.subColor))
                    .accessibilityIdentifier("marginInfoReadout")
            }
        }
    }
}
