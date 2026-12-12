// Purpose: Shared bottom reader chrome for EPUB and PDF. Carries the
// progress scrubber, position labels, and reading toolbar.
//
// Layout mirrors `dev-docs/designs/shpindle-fidelity-v1/project/shpindle-reader.jsx`
// `ReaderBottomChrome`. The toolbar buttons post the WI-6b reader
// notifications (`.readerOpenContents` / `.readerOpenNotes` /
// `.readerOpenDisplay`) rather than taking handler
// closures, so the chrome composes inside any container with no
// closure plumbing through the per-format host views.
//
// @coordinates-with: ReaderTopChrome.swift, ReaderChromeButton.swift,
//   ReaderThemeV2.swift, ReadingProgressBar.swift (reused clamp/snap
//   statics), ReaderNotifications.swift, ReaderContainerView.swift
//   (observes the toolbar notifications)

import SwiftUI

/// Re-skinned bottom reader chrome (Feature #60 WI-6b). Composed inside
/// each paginated format container with that format's own `progress`
/// binding + `onSeek` closure.
struct ReaderBottomChrome: View {
    static let toolbarHorizontalPadding: CGFloat = 12
    /// Visual-identity-v2 theme tokens for the active book.
    let theme: ReaderThemeV2
    /// Reading progress, 0...1. Two-way so the scrubber thumb tracks
    /// programmatic position changes (page turns) as well as drags.
    @Binding var progress: Double
    /// Called with the resolved (clamped + step-snapped) fraction when
    /// the user scrubs.
    let onSeek: (Double) -> Void
    /// Discrete seek granularity — e.g. PDF page count so the scrubber
    /// snaps to page boundaries. `nil` for continuous (TXT / MD / EPUB).
    var discreteSteps: Int? = nil
    /// Leading position label under the scrubber (e.g. "Page 3" or
    /// "45%"). Format-supplied — the design's "Page N" is one instance.
    let leadingLabel: String
    /// Trailing PAGES readout (e.g. "414 pages left in book",
    /// "Chapter 8 of 54", a percent) — the default readout. Feature #101:
    /// session time no longer lives here; it moved inside the time readout.
    let trailingLabel: String

    /// When supplied, keep the scrubber thumb at the drag or pending seek target.
    var seekPreview: ReaderScrubPreview? = nil

    /// Optional spoken labels for the format's position readouts.
    var leadingAccessibilityLabel: String? = nil
    var trailingAccessibilityLabel: String? = nil

    /// Feature #101: the combined time readout
    /// ("12m read · 6h 40m total"). nil until session time accrues and the
    /// book totals attach — the trailing label pins the pages readout and
    /// the tap is inert.
    var timeTrailingLabel: String? = nil

    /// Feature #101: the book key + per-book settings base URL for the
    /// persisted readout choice. nil (previews / non-book surfaces)
    /// disables persistence — the choice is session-local.
    var bookFingerprintKey: String? = nil
    var perBookBaseURL: URL? = nil

    var linkHistoryControls: ReaderLinkHistoryControls? = nil

    /// Task 0108: "2h 10m left" between the position and trailing readouts.
    /// nil = off; nothing renders.
    var timeLeftLabel: String? = nil
    var timeLeftAccessibilityLabel: String? = nil
    /// Task 0120: the label is "Estimating pace…" (no figure yet). Same styling;
    /// only the accessibility identifier differs.
    var timeLeftIsEstimating: Bool = false

    /// Task 0078: when true the leading page label opens Go to page.
    var goToPageEnabled: Bool = false
    /// Task 0078: VoiceOver value for the scrubber ("Page X of Y") for readers
    /// without a `seekPreview`.
    var scrubberValueLabel: ((Double) -> String)? = nil

    /// Task 0023 (finding #9): whether the active reader engine supports ink drawing.
    /// Only the Readium EPUB engine passes `true`; all other engines omit the Draw button.
    var supportsInkDrawing: Bool = false

    /// Task 0016: teammate chips; empty for a solo reader or when presence is off.
    var teammates: TeammateChromeState = TeammateChromeState()

    /// Feature #101: the current readout. Seeded from the persisted
    /// per-book choice on appear; toggled by tapping the trailing label.
    @State private var metricsReadout: ReaderMetricsReadout = .pages
    /// Text scales with Dynamic Type; the rows grow instead of overlapping.
    @ScaledMetric(relativeTo: .caption2) private var statusFontSize: CGFloat = 11
    @ScaledMetric(relativeTo: .caption2) private var toolbarLabelSize: CGFloat = 10
    @ScaledMetric(relativeTo: .body) private var toolbarIconSize: CGFloat = 17

    var body: some View {
        // Three rows, each with its own height (task 0131): scrubber, status
        // labels, toolbar. Nothing is overlaid, so no row can draw on another.
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                linkHistoryControls
                trackArea
            }
            .padding(.horizontal, 16)
            .padding(.top, teammates.markers.isEmpty ? 4 : 6)
            .frame(minHeight: ReaderLinkHistoryControls.targetHeight)
            statusRow
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 10)
            toolbar
        }
        .padding(.vertical, 4)
        .background(theme.readerChromeBackground, ignoresSafeAreaEdges: [.bottom, .horizontal])
        .overlay(alignment: .top) {
            Color(theme.ruleColor).frame(height: 0.5)
        }
    }

    // MARK: - Scrubber + labels

    /// The scrubber, with teammate ticks and chips drawn inside its own row.
    private var trackArea: some View {
        ZStack(alignment: .bottom) {
            ReaderScrubber(
                theme: theme,
                progress: $progress,
                onSeek: onSeek,
                discreteSteps: discreteSteps,
                seekPreview: seekPreview,
                valueLabel: scrubberValueLabel
            )
            .frame(height: 24)
            if !teammates.markers.isEmpty { TeammateTrackMarkers(markers: teammates.markers) }
        }
    }

    private var statusRow: some View {
        HStack {
            leadingText
            if !teammates.onPage.isEmpty { TeammateOnPageChips(members: teammates.onPage) }
            Spacer(minLength: 16)
            if let timeLeftLabel {
                Text(timeLeftLabel)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
                    .accessibilityLabel(timeLeftAccessibilityLabel ?? timeLeftLabel)
                    .accessibilityIdentifier(
                        timeLeftIsEstimating ? "readerTimeLeftEstimating" : "readerTimeLeft")
            }
            // Feature #101: the trailing label is a tap target cycling
            // page ↔ time readouts (design RTMetricsLine). It never
            // wraps; the leading label truncates instead.
            if ReaderMetricsReadout.isShown(label: trailingLabel) {
                Button {
                    let next = metricsReadout.toggled(
                        hasTimeReadout: timeTrailingLabel != nil)
                    guard next != metricsReadout else { return }
                    metricsReadout = next
                    persistReadoutChoice(next)
                } label: {
                    Text(metricsReadout.displayLabel(
                        pages: trailingLabel, time: timeTrailingLabel))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityLabel(metricsReadout.displayLabel(
                            pages: trailingAccessibilityLabel ?? trailingLabel, time: timeTrailingLabel))
                }
                // Gate-4 r1 Medium: with no time readout the tap is inert —
                // suppress the pressed flash too, not just the cycle.
                .buttonStyle(MetricsReadoutButtonStyle(
                    theme: theme, showsPressedFill: timeTrailingLabel != nil))
                .layoutPriority(1)
                .accessibilityIdentifier("readerMetricsReadout")
            }
        }
        .font(.system(size: min(statusFontSize, 20)))
        .monospacedDigit()
        .foregroundStyle(Color(theme.subColor))
        .onAppear { resolvePersistedReadout() }
        // Gate-4 r1 Medium: the chrome instance can be reused for a
        // different book (host swap under the same container) — re-resolve
        // the persisted choice when the book identity changes.
        .onChange(of: bookFingerprintKey) { resolvePersistedReadout() }
    }

    /// Debug-only: `-hudLongLeadingLabel` swaps in a very long chapter label so the
    /// UI tests can check truncation (task 0131). Release builds always use the real label.
    private var displayedLeadingLabel: String {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-hudLongLeadingLabel") {
            return "\(leadingLabel) · The Adventure of the Extraordinarily Long Chapter Title That Never Seems to End"
        }
        #endif
        return leadingLabel
    }

    @ViewBuilder
    private var leadingText: some View {
        let label = Text(displayedLeadingLabel)
            .lineLimit(1)
            .truncationMode(.tail)
        if goToPageEnabled {
            Button {
                NotificationCenter.default.post(name: .readerOpenGoToPage, object: nil)
            } label: {
                label
                    // Bigger hit area without changing layout height: pad,
                    // set the tap shape, then cancel the padding (a layout
                    // shift would make the chrome jump when the page map arrives).
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                    .padding(.vertical, -6)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(leadingAccessibilityLabel ?? leadingLabel)
            .accessibilityHint("Opens Go to page")
            .accessibilityIdentifier("readerProgressLabel")
        } else {
            label
                .accessibilityLabel(leadingAccessibilityLabel ?? leadingLabel)
                .accessibilityIdentifier("readerProgressLabel")
        }
    }

    /// Feature #101: seeds `metricsReadout` from the book's persisted choice
    /// (pages when absent / unknown / non-book surface).
    private func resolvePersistedReadout() {
        guard let bookFingerprintKey, let perBookBaseURL else {
            metricsReadout = .pages
            return
        }
        metricsReadout = ReaderMetricsReadout.resolve(
            persisted: PerBookSettingsStore.settings(
                for: bookFingerprintKey, baseURL: perBookBaseURL
            )?.metricsReadout)
    }

    /// Feature #101: persists the readout choice per book through the shared
    /// read-modify-write helper (Gate-2 M2 — never hand-merge the JSON).
    private func persistReadoutChoice(_ readout: ReaderMetricsReadout) {
        guard let bookFingerprintKey, let perBookBaseURL else { return }
        try? PerBookSettingsStore.update(
            for: bookFingerprintKey, baseURL: perBookBaseURL
        ) { $0.metricsReadout = readout.rawValue }
    }

    // MARK: - Toolbar

    /// Returns the toolbar buttons visible for the active reader engine (finding #9).
    nonisolated static func visibleButtons(supportsInkDrawing: Bool) -> [ReaderBottomChromeButton] {
        supportsInkDrawing
            ? ReaderBottomChromeButton.allCases
            : ReaderBottomChromeButton.allCases.filter { $0 != .draw }
    }

    private var toolbar: some View {
        HStack(spacing: 0) {
            ForEach(Self.visibleButtons(supportsInkDrawing: supportsInkDrawing), id: \.self) { button in
                toolbarButton(button)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, Self.toolbarHorizontalPadding)
    }

    private func toolbarButton(_ button: ReaderBottomChromeButton) -> some View {
        // Per the design, a non-accent button draws its icon in `ink`
        // but its label in the dimmer `sub` token; the accent variant
        // draws both in `accent`.
        let iconColor = button.isAccent ? Color(theme.accentColor) : Color(theme.inkColor)
        let labelColor = button.isAccent ? Color(theme.accentColor) : Color(theme.subColor)
        return Button {
            NotificationCenter.default.post(name: Self.notification(for: button), object: nil)
        } label: {
            VStack(spacing: 2) {
                Image(systemName: Self.symbol(for: button))
                    .font(.system(size: min(toolbarIconSize, 28), weight: .regular))
                    .foregroundStyle(iconColor)
                Text(Self.label(for: button))
                    .font(.system(size: min(toolbarLabelSize, 18), weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(labelColor)
            }
            .padding(.vertical, 4)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier(button.accessibilityIdentifier)
    }

    // MARK: - Per-button mapping

    /// Toolbar notification posted on tap. `ReaderContainerView`
    /// observes all three and presents the matching sheet/panel.
    static func notification(for button: ReaderBottomChromeButton) -> Notification.Name {
        switch button {
        case .contents: return .readerOpenContents
        case .notes:    return .readerOpenNotes
        case .draw:     return .readerToggleDrawMode
        case .display:  return .readerOpenDisplay
        }
    }

    private static func symbol(for button: ReaderBottomChromeButton) -> String {
        switch button {
        case .contents: return "list.bullet"
        case .notes:    return "highlighter"
        case .draw:     return "pencil.tip"
        case .display:  return "textformat.size"
        }
    }

    private static func label(for button: ReaderBottomChromeButton) -> String {
        switch button {
        case .contents: return "Contents"
        case .notes:    return "Notes"
        case .draw:     return "Draw"
        case .display:  return "Display"
        }
    }
}

// (Feature #60 WI-6b `ReaderScrubber` and `ReaderToolbarActionObservers`
// moved to their own files for the ~300-line budget — see
// ReaderScrubber.swift / ReaderToolbarActionObservers.swift.)

/// Feature #101: the design's pressed state — a subtle rounded fill behind
/// the trailing label while the finger is down (RTMetricsLine `pressed`).
/// `showsPressedFill` is false while the tap is inert (no time readout) so
/// the pinned-pages state gives no pressed flash (Gate-4 r1 Medium).
private struct MetricsReadoutButtonStyle: ButtonStyle {
    let theme: ReaderThemeV2
    let showsPressedFill: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 7).fill(
                    configuration.isPressed && showsPressedFill
                        ? (theme.isDark
                            ? Color.white.opacity(0.08)
                            : Color.black.opacity(0.06))
                        : Color.clear
                )
            )
            // Widen the tap shape sideways and downward only (constant insets):
            // growing upward would cover the progress scrubber's track/thumb.
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
            .contentShape(Rectangle())
            .padding(.horizontal, -16)
            .padding(.bottom, -8)
            .padding(.vertical, -1)
    }
}
