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
        return (max(safeTop, base), max(safeBottom, base))
    }

    /// Padding that seats the bottom readout inside the bottom margin, centred
    /// between the text block's bottom edge and the screen edge, and never
    /// below the home-indicator safe area (the label's bottom edge stays at or
    /// above `safeBottom`).
    static func readoutBottomPadding(contentBottom: CGFloat, safeBottom: CGFloat) -> CGFloat {
        let centred = (contentBottom - labelHeight) / 2
        return max(0, max(centred, min(safeBottom, contentBottom - labelHeight)))
    }

    /// Per-side extra inset (pt) that makes the text block's height a whole
    /// number of lines. `viewportHeight` is the page height at the base insets,
    /// `pitch` the body line pitch. Whole-line pagination otherwise leaves the
    /// remainder (up to one line) under the last line, so the bottom margin
    /// reads larger than the top; splitting it between top and bottom evens
    /// them out. 0 when the inputs are unusable.
    static func lineFitExtra(viewportHeight: CGFloat, pitch: CGFloat) -> CGFloat {
        guard pitch.isFinite, viewportHeight.isFinite, pitch >= 8, viewportHeight > pitch else { return 0 }
        let remainder = viewportHeight.truncatingRemainder(dividingBy: pitch)
        return remainder.rounded() / 2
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
