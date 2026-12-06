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

    /// Padding that seats the clock inside the top margin (label's bottom edge
    /// `labelGap` above the text block, never above the screen edge).
    static func clockTopPadding(contentTop: CGFloat) -> CGFloat {
        max(0, contentTop - labelHeight - labelGap)
    }

    /// Padding that seats the percent inside the bottom margin, just below the text block.
    static func percentBottomPadding(contentBottom: CGFloat) -> CGFloat {
        max(0, contentBottom - labelHeight - labelGap)
    }
}

/// Top (time) and bottom (percent) margin labels, themed with `subColor`.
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
            if showClock { clock }
            Spacer()
            if showPercent { percent }
        }
        // Same margin geometry as the Readium navigator (see `contentInsets`), so
        // the labels sit in the margins and never over text in any orientation.
        .padding(.top, ReaderMarginInfo.clockTopPadding(contentTop: insets.top))
        .padding(.bottom, ReaderMarginInfo.percentBottomPadding(contentBottom: insets.bottom))
        .ignoresSafeArea()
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
