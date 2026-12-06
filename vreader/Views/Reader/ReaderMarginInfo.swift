// Purpose: Task 0007 — small low-contrast readouts (time, percent read) drawn in
// the top/bottom margins while the reader is full screen (chrome hidden).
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

/// Top (time) and bottom (percent) margin labels, themed with `subColor`.
struct ReaderMarginInfoOverlay: View {
    let theme: ReaderThemeV2
    let progress: Double
    let showPercent: Bool
    let showClock: Bool

    var body: some View {
        VStack {
            if showClock { clock }
            Spacer()
            if showPercent { percent }
        }
        // Status bar is hidden in full screen, so the safe area is 0 at the top;
        // sit below the Dynamic Island (~48pt) and above the text block.
        .padding(.top, 56)
        .padding(.bottom, 18)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var clock: some View {
        TimelineView(.everyMinute) { context in
            label(ReaderMarginInfo.timeText(context.date), id: "marginInfoClock")
        }
    }

    private var percent: some View {
        label(ReaderMarginInfo.percentText(progress), id: "marginInfoPercent")
    }

    private func label(_ text: String, id: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .regular).monospacedDigit())
            .foregroundStyle(Color(theme.subColor))
            .accessibilityIdentifier(id)
    }
}
