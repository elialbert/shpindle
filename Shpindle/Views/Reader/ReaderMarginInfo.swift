// Purpose: Task 0007 — small low-contrast readouts (time, percent read) drawn in
// the bottom margin while the reader is full screen (chrome hidden).
// Formatting is pure/static for unit tests; the clock ticks once a minute.
//
// @coordinates-with: ReadiumEPUBHost.swift, ReaderSettingsStore.swift

import SwiftUI

enum ReaderMarginInfo {
    /// "43%" for a 0…1 fraction; clamps and treats NaN as 0. Rounds down, so
    /// "100%" appears only at the very end of the book.
    static func percentText(_ fraction: Double) -> String {
        let clamped = fraction.isNaN ? 0 : min(max(fraction, 0), 1)
        return "\(Int((clamped * 100 + 1e-9).rounded(.down)))%"
    }

    /// Shown in place of the percent until the first real location arrives.
    static let loadingText = String(localized: "Loading\u{2026}")
    /// The VoiceOver form of `loadingText`.
    static let loadingAccessibilityText = String(localized: "Loading")

    /// The percent readout: "Loading…" while no location is known yet, so a
    /// genuine 0% at the start of a book still reads "0%".
    static func percentReadout(_ fraction: Double, hasLocation: Bool) -> String {
        hasLocation ? percentText(fraction) : loadingText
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
    static let labelHeight: CGFloat = 14
    static let labelGap: CGFloat = 4
    /// Floor for the top safe area. Keeps the page still when hiding the status
    /// bar shrinks the safe area (devices without a sensor housing, landscape).
    static let minTopSafeArea: CGFloat = 24
    /// Reading margin below the top safe area.
    static let pageTopMargin: CGFloat = 8
    /// Reading margin above the bottom safe area; holds the readout label.
    static let pageBottomMargin: CGFloat = labelHeight + labelGap

    @MainActor
    static func dismissTapStrip(onTap: @escaping () -> Void) -> some View {
        Color.clear
            .frame(height: pageBottomMargin)
            .contentShape(Rectangle())
            .onTapGesture(perform: onTap)
            .accessibilityHidden(true)
    }

    /// Distance from the screen top to the page. Independent of the reader
    /// chrome, which is drawn over the page (task 0042).
    static func pageTopInset(safeTop: CGFloat) -> CGFloat {
        max(minTopSafeArea, safeTop) + pageTopMargin
    }

    /// Distance from the screen bottom to the readout label: on the home
    /// indicator safe area, so it stays inside `pageBottomMargin`.
    static func readoutBottomPadding(safeBottom: CGFloat) -> CGFloat {
        max(labelGap, safeBottom)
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

    /// The inset to take off a page `viewportHeight` tall: the line-fit share,
    /// rounded so the web view left over is a whole number of points. WebKit
    /// lays a page out in whole points, so in a 746⅔ pt view the content is
    /// 747 pt, and that ⅓ pt of scroll cancels vertical drags (task 0060).
    /// Rounds the web view up where there is room, so no line is lost.
    static func pagedBottomInset(viewportHeight: CGFloat, extra: CGFloat) -> CGFloat {
        let share = lineFitBottomInset(for: extra)
        guard viewportHeight.isFinite, viewportHeight >= 1 else { return share }
        // The tolerance keeps float noise from adding a point.
        let height = min(viewportHeight.rounded(.down), (viewportHeight - share - 0.001).rounded(.up))
        return viewportHeight - height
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
    var hasLocation = true
    let showPercent: Bool
    let showClock: Bool

    var body: some View {
        let safeBottom = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow?.safeAreaInsets.bottom }.first ?? 0
        return VStack {
            Spacer()
            readout
                .frame(height: ReaderMarginInfo.labelHeight)
        }
        // Inside `pageBottomMargin`, so the label never covers text.
        .padding(.bottom, ReaderMarginInfo.readoutBottomPadding(safeBottom: safeBottom))
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var readout: some View {
        TimelineView(.everyMinute) { context in
            let text = ReaderMarginInfo.readoutText(
                clock: showClock ? ReaderMarginInfo.timeText(context.date) : nil,
                percent: showPercent
                    ? ReaderMarginInfo.percentReadout(progress, hasLocation: hasLocation) : nil)
            if let text {
                Text(text)
                    .font(.system(size: 11, weight: .regular).monospacedDigit())
                    .foregroundStyle(Color(theme.subColor))
                    .accessibilityIdentifier("marginInfoReadout")
            }
        }
    }
}
