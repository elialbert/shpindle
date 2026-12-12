// Purpose: Custom accent-track slider row for the Reader Settings panel
// (feature #66 WI-1). Replaces the native `Slider` in the panel's
// font-size and line-spacing sections with the design bundle's
// `SliderRow` (`dev-docs/designs/shpindle-fidelity-v1/project/shpindle-panels.jsx`):
// a 14 pt-radius tinted container holding a leading glyph, a 4 pt
// accent-filled track with a 22 pt white thumb, and a trailing glyph.
//
// Key decisions:
// - `CGFloat`-native API. The real bindings (`TypographySettings.fontSize`
//   / `lineSpacing`) are `CGFloat`; a `Double` round-trip would be lossy
//   ceremony (feature #66 Gate-2 round-1 finding 3).
// - Accessibility: the custom track has no innate adjustable semantics,
//   so the row is backed by `.accessibilityRepresentation { Slider(...) }`
//   — VoiceOver / Switch Control / Voice Control see a genuine native
//   slider (label, value, increment/decrement). The container also keeps
//   a 44 pt minimum hit target (feature #66 Gate-2 round-1 finding 4).
// - Continuous binding updates during drag, as the native `Slider` did
//   (feature #66 plan risk 2). A caller whose update is expensive (font
//   size) debounces in its binding (`DebouncedSliderValue`).
// - Theme-tinted: the track / fill / glyphs read the active
//   `ReaderThemeV2` so contrast holds across all 5 sheet surfaces
//   (feature #66 plan risk 3).
//
// @coordinates-with: Shpindle/Views/Reader/ReaderSettingsPanel.swift,
//   Shpindle/Models/TypographySettings.swift, Shpindle/Models/ReaderThemeV2.swift

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// A custom accent-track slider row mirroring the design's `SliderRow`.
/// Supports either a continuous `range` + `step` (line spacing) or an explicit
/// list of discrete `stops` with visible tick marks and per-step haptics
/// (font size, Task 0020).
struct SettingsSliderRow: View {

    /// A leading / trailing slider affordance — the design draws either a
    /// typeface `Aa` letter (font-size row) or an SF Symbol (line-spacing
    /// row). Pure value type so the row's affordances are testable.
    enum Glyph: Equatable {
        /// A text glyph at a point size — the design's `Aa` size letters.
        case text(String, size: CGFloat)
        /// An SF Symbol glyph — the line-spacing row's leading/trailing icons.
        case symbol(String)
    }

    /// The bound value — updated during drag.
    @Binding var value: CGFloat
    /// The legal value range (e.g. `TypographySettings.lineSpacingRange`).
    let range: ClosedRange<CGFloat>
    /// The quantization step (0.1× for line spacing; ignored when `stops` is set).
    let step: CGFloat
    /// Optional sorted discrete stops (Task 0020). When non-empty, the track
    /// renders a visible tick mark for each stop, snaps to them, and fires a
    /// light haptic on each stop transition.
    let stops: [CGFloat]?
    /// The leading affordance, shown left of the track.
    let leading: Glyph
    /// The trailing affordance, shown right of the track.
    let trailing: Glyph
    /// VoiceOver label for the slider (e.g. "Font size").
    let accessibilityLabel: String
    var reset: Reset?
    var valueText: String?
    /// VoiceOver value for the stepped slider; defaults to "N pt" (font size).
    var accessibilityValue: (@Sendable (CGFloat) -> String)?

    struct Reset {
        let title: String
        let value: CGFloat
        var buttonTitle = "Reset"
    }

    /// The active reader theme — drives track / fill / glyph contrast.
    var theme: ReaderThemeV2 = .default

    #if canImport(UIKit)
    @State private var haptic = UIImpactFeedbackGenerator(style: .light)
    #endif

    init(
        value: Binding<CGFloat>,
        range: ClosedRange<CGFloat>,
        step: CGFloat,
        leading: Glyph,
        trailing: Glyph,
        accessibilityLabel: String,
        theme: ReaderThemeV2 = .default,
        reset: Reset? = nil,
        valueText: String? = nil
    ) {
        self._value = value
        self.range = range
        self.step = step
        self.stops = nil
        self.leading = leading
        self.trailing = trailing
        self.accessibilityLabel = accessibilityLabel
        self.theme = theme
        self.reset = reset
        self.valueText = valueText
    }

    /// Stepped-slider initializer with explicit discrete stops, visible tick
    /// marks, and per-step haptic feedback (Task 0020).
    init(
        value: Binding<CGFloat>,
        stops: [CGFloat],
        leading: Glyph,
        trailing: Glyph,
        accessibilityLabel: String,
        theme: ReaderThemeV2 = .default,
        reset: Reset? = nil,
        accessibilityValue: (@Sendable (CGFloat) -> String)? = nil
    ) {
        self.accessibilityValue = accessibilityValue
        let sorted = stops.sorted()
        let lo = sorted.first ?? 0
        let hi = sorted.last ?? lo
        self._value = value
        self.range = lo...hi
        self.step = 1
        self.stops = sorted.isEmpty ? nil : sorted
        self.leading = leading
        self.trailing = trailing
        self.accessibilityLabel = accessibilityLabel
        self.theme = theme
        self.reset = reset
    }

    // MARK: - Pure value math (testable)

    /// Maps `value` onto a 0...1 track fraction, clamped so the thumb
    /// never escapes the track. A degenerate (single-point) range pins
    /// the fraction to 0 — no divide-by-zero.
    static func progress(for value: CGFloat, in range: ClosedRange<CGFloat>) -> CGFloat {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        let raw = (value - range.lowerBound) / span
        return min(max(raw, 0), 1)
    }

    /// Snaps an arbitrary value to the nearest `step` within `range`.
    static func quantize(
        _ value: CGFloat, in range: ClosedRange<CGFloat>, step: CGFloat
    ) -> CGFloat {
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        guard step > 0 else { return clamped }
        let steps = ((clamped - range.lowerBound) / step).rounded()
        let snapped = range.lowerBound + steps * step
        return min(max(snapped, range.lowerBound), range.upperBound)
    }

    /// Maps a 0...1 track fraction back to a quantized in-range value —
    /// the inverse of `progress`. An over-drag past the track edge still
    /// resolves in-range.
    static func value(
        atFraction fraction: CGFloat, in range: ClosedRange<CGFloat>, step: CGFloat
    ) -> CGFloat {
        let clampedFraction = min(max(fraction, 0), 1)
        let span = range.upperBound - range.lowerBound
        let raw = range.lowerBound + clampedFraction * span
        return quantize(raw, in: range, step: step)
    }

    /// Maps `value` onto a 0...1 fraction along evenly-spaced discrete `stops`.
    /// Exact stops land dead-center on their tick (`i / (n - 1)`); an existing
    /// saved value between two stops interpolates cleanly between their ticks
    /// without mutating it. Out-of-bounds values clamp to `0` or `1`.
    static func progress(for value: CGFloat, inStops stops: [CGFloat]) -> CGFloat {
        guard stops.count >= 2 else { return 0 }
        if value <= stops[0] { return 0 }
        let last = stops.count - 1
        if value >= stops[last] { return 1 }
        let intervals = CGFloat(last)
        for i in 0..<last {
            let lo = stops[i]
            let hi = stops[i + 1]
            if value <= hi {
                let seg = hi - lo
                let t = seg > 0 ? (value - lo) / seg : 0
                return (CGFloat(i) + t) / intervals
            }
        }
        return 1
    }

    /// Maps a 0...1 track fraction to the nearest discrete stop in `stops`.
    static func value(atFraction fraction: CGFloat, inStops stops: [CGFloat]) -> CGFloat {
        guard !stops.isEmpty else { return 0 }
        guard stops.count >= 2 else { return stops[0] }
        let clamped = min(max(fraction, 0), 1)
        let idx = Int((clamped * CGFloat(stops.count - 1)).rounded())
        return stops[min(max(idx, 0), stops.count - 1)]
    }

    /// Returns the index of the stop in `stops` nearest to `value`.
    static func nearestStopIndex(for value: CGFloat, inStops stops: [CGFloat]) -> Int {
        guard stops.count >= 2 else { return 0 }
        var bestIdx = 0
        var bestDist = abs(stops[0] - value)
        for i in 1..<stops.count {
            let d = abs(stops[i] - value)
            if d < bestDist {
                bestDist = d
                bestIdx = i
            }
        }
        return bestIdx
    }

    /// Track fraction for the active mode (discrete `stops` or continuous `range`).
    private var currentFraction: CGFloat {
        if let stops, !stops.isEmpty {
            return Self.progress(for: value, inStops: stops)
        }
        return Self.progress(for: value, in: range)
    }

    /// Resolves a 0...1 track fraction to a value for the active mode.
    private func resolvedValue(atFraction fraction: CGFloat) -> CGFloat {
        if let stops, !stops.isEmpty {
            return Self.value(atFraction: fraction, inStops: stops)
        }
        return Self.value(atFraction: fraction, in: range, step: step)
    }

    // MARK: - Layout constants

    /// Horizontal padding inside the row container (design's `14`).
    static let horizontalPadding: CGFloat = 14
    /// Spacing between glyph columns and the track (design's `gap: 12`).
    static let columnSpacing: CGFloat = 12
    /// Leading glyph column width (design's `width: 24`).
    static let leadingGlyphWidth: CGFloat = 24
    /// Trailing glyph column width (design's `width: 28`).
    static let trailingGlyphWidth: CGFloat = 28

    /// The track's x-origin within a full-row width — left padding +
    /// leading glyph column + one inter-column gap.
    static var trackOriginX: CGFloat {
        horizontalPadding + leadingGlyphWidth + columnSpacing
    }

    /// The track's drawn width for a given full-row width — the row
    /// width minus both paddings, both glyph columns, and both gaps.
    /// Never negative (a too-narrow row pins the track to zero width).
    static func trackWidth(forRowWidth rowWidth: CGFloat) -> CGFloat {
        let consumed = 2 * horizontalPadding
            + leadingGlyphWidth + trailingGlyphWidth
            + 2 * columnSpacing
        return max(0, rowWidth - consumed)
    }

    /// Maps an x-position measured in the FULL ROW's coordinate space to
    /// a 0...1 track fraction. A touch landing in the leading-glyph zone
    /// resolves to 0, the trailing zone to 1 — so the entire 44 pt row
    /// is a live hit target, not just the 24 pt-tall track (feature #66
    /// Gate-4 round-1 Medium finding).
    static func trackFraction(forRowX rowX: CGFloat, rowWidth: CGFloat) -> CGFloat {
        let width = trackWidth(forRowWidth: rowWidth)
        guard width > 0 else { return 0 }
        let local = rowX - trackOriginX
        return min(max(local / width, 0), 1)
    }

    // MARK: - Body

    /// The row's fixed content height — the design's 24 pt track plus
    /// 12 pt vertical padding top and bottom (`12 + 24 + 12`). Definite
    /// so the body's `GeometryReader` lays out inside a `List` row
    /// (a bare `GeometryReader` has no intrinsic height and would
    /// collapse). Comfortably exceeds the 44 pt accessibility minimum.
    static let rowHeight: CGFloat = 48

    var body: some View {
        VStack(spacing: 4) {
            if let reset {
                header(reset)
            }
            slider
        }
    }

    private func header(_ reset: Reset) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                headerLabel(reset, wraps: false)
                if canReset {
                    resetButton(reset)
                        .fixedSize()
                }
            }

            // Keep the action readable when the title and button cannot
            // share a line at accessibility sizes.
            VStack(alignment: .leading, spacing: 4) {
                headerLabel(reset, wraps: false)
                if canReset {
                    resetButton(reset)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // Last resort: the value gets its own line and both texts wrap.
            VStack(alignment: .leading, spacing: 4) {
                headerLabel(reset, wraps: true)
                if canReset {
                    resetButton(reset)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(Color(theme.subColor))
        // Zero-inset List rows can clip content at their rounded corners.
        .padding(.horizontal, Self.horizontalPadding)
    }

    private func headerLabel(_ reset: Reset, wraps: Bool) -> some View {
        let layout = wraps
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Text(reset.title)
                .fixedSize(horizontal: !wraps, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if !wraps {
                Spacer(minLength: 0)
            }
            if let valueText {
                // A short run of digits never wraps; keep it whole in every variant.
                Text(valueText)
                    .monospacedDigit()
                    .fixedSize(horizontal: true, vertical: true)
            }
        }
        // The double-tap reset target: 44 pt minimum, set on the view that owns
        // the gesture so the extra height is part of its hit region.
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: resetValue)
    }

    private func resetButton(_ reset: Reset) -> some View {
        Button(reset.buttonTitle, action: resetValue)
            .buttonStyle(.borderless)
            .foregroundStyle(Color(theme.accentColor))
            .accessibilityLabel("\(reset.title): \(reset.buttonTitle)")
    }

    private var slider: some View {
        GeometryReader { geo in
            let rowWidth = geo.size.width
            HStack(spacing: Self.columnSpacing) {
                glyphView(leading)
                    .frame(width: Self.leadingGlyphWidth)
                track(rowWidth: rowWidth)
                glyphView(trailing)
                    .frame(width: Self.trailingGlyphWidth)
            }
            .padding(.horizontal, Self.horizontalPadding)
            .padding(.vertical, 12)
            .frame(width: rowWidth, height: geo.size.height)
            .background(RoundedRectangle(cornerRadius: 14).fill(containerFill))
            #if canImport(UIKit)
            .overlay {
                SliderTouchSurface(
                    onDragBegan: { haptic.prepare() },
                    onMove: { updateValue(at: $0, rowWidth: rowWidth) },
                    onReset: resetValue
                )
            }
            #endif
        }
        .frame(height: Self.rowHeight)
        // The element keeps one structure at and away from the default, so
        // VoiceOver focus survives an adjustment. Reset is a no-op at default.
        .accessibilityRepresentation {
            if reset != nil {
                accessibleSlider
                    .accessibilityAction(named: Text("Reset to default"), resetValue)
            } else {
                accessibleSlider
            }
        }
    }

    private var canReset: Bool {
        // Quantized values can differ from their decimal defaults by rounding error.
        guard let reset else { return false }
        return abs(value - reset.value) > 0.000001
    }

    private func resetValue() {
        guard let reset, canReset else { return }
        value = reset.value
        #if canImport(UIKit)
        haptic.impactOccurred()
        #endif
    }

    private func updateValue(at rowX: CGFloat, rowWidth: CGFloat) {
        guard rowWidth > 0 else { return }
        let fraction = Self.trackFraction(forRowX: rowX, rowWidth: rowWidth)
        let newValue = resolvedValue(atFraction: fraction)
        if newValue != value {
            value = newValue
            #if canImport(UIKit)
            if stops != nil {
                haptic.impactOccurred()
                haptic.prepare()
            }
            #endif
        }
    }

    /// Travel from touch-down before the direction is decided.
    nonisolated static let panSlop: CGFloat = 8

    /// Note: UIKit only consults this once, when the pan leaves `.possible`
    /// (after its own ~10 pt threshold), so the slop mainly biases ~40° drags
    /// toward the list.
    /// Direction of the accumulated travel from touch-down: horizontal only
    /// once it passes the slop and dominates. Ties and short travel go to the list.
    nonisolated static func isHorizontalDrag(_ translation: CGPoint) -> Bool {
        abs(translation.x) >= panSlop && abs(translation.x) > abs(translation.y)
    }

    /// Longest gap between two touch-ups that still counts as a double tap.
    nonisolated static let doubleTapWindow: TimeInterval = 0.35
    /// Farthest the second tap may land from the first.
    nonisolated static let doubleTapReach: CGFloat = 44

    struct TrackTap: Equatable {
        let time: TimeInterval
        let location: CGPoint
    }

    /// Whether `tap` completes a double tap. The first tap has already moved
    /// the slider, so nothing waits on this.
    nonisolated static func isSecondTap(_ tap: TrackTap, after previous: TrackTap?) -> Bool {
        guard let previous else { return false }
        return tap.time - previous.time <= doubleTapWindow
            && hypot(tap.location.x - previous.location.x, tap.location.y - previous.location.y) <= doubleTapReach
    }

    @ViewBuilder
    private var accessibleSlider: some View {
        if let stops, stops.count >= 2 {
            Slider(
                value: Binding<Double>(
                    get: { Double(Self.nearestStopIndex(for: value, inStops: stops)) },
                    set: { idx in
                        let clamped = min(max(Int(idx.rounded()), 0), stops.count - 1)
                        let next = stops[clamped]
                        if next != value { value = next }
                    }
                ),
                in: 0...Double(stops.count - 1),
                step: 1
            )
            .accessibilityLabel(accessibilityLabel)
            .accessibilityValue(accessibilityValue?(value) ?? "\(Int(value.rounded())) pt")
        } else {
            Slider(
                value: Binding(
                    get: { value },
                    set: { value = Self.quantize($0, in: range, step: step) }
                ),
                in: range,
                step: step
            )
            .accessibilityLabel(accessibilityLabel)
            .accessibilityValue(valueText ?? Double(value).formatted(.number.precision(.fractionLength(0...2))))
        }
    }

    /// The 4 pt accent-filled track, optional discrete tick marks, and the
    /// 22 pt white thumb. The track is purely visual — the drag gesture lives
    /// on the outer row so the full 44 pt height is interactive.
    private func track(rowWidth: CGFloat) -> some View {
        let width = Self.trackWidth(forRowWidth: rowWidth)
        let fraction = currentFraction
        return ZStack(alignment: .leading) {
            Capsule()
                .fill(trackColor)
                .frame(height: 4)
            Capsule()
                .fill(Color(theme.accentColor))
                .frame(width: max(0, width * fraction), height: 4)
            if let stops, stops.count >= 2 {
                tickMarks(count: stops.count, trackWidth: width, filledFraction: fraction)
            }
            thumb(trackWidth: width, fraction: fraction)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 24)
    }

    private func tickMarks(count: Int, trackWidth: CGFloat, filledFraction: CGFloat) -> some View {
        let intervals = CGFloat(count - 1)
        return ZStack(alignment: .leading) {
            ForEach(0..<count, id: \.self) { index in
                let stopFraction = CGFloat(index) / intervals
                let filled = stopFraction <= filledFraction + 0.001
                Capsule()
                    .fill(filled ? Color(theme.accentColor) : unfilledTickColor)
                    .frame(width: 2, height: 10)
                    .offset(x: trackWidth * stopFraction - 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func thumb(trackWidth: CGFloat, fraction: CGFloat) -> some View {
        Circle()
            .fill(Color.white)
            .frame(width: 22, height: 22)
            .shadow(color: .black.opacity(0.18), radius: 2, x: 0, y: 1)
            .overlay(
                Circle().strokeBorder(Color.black.opacity(0.06), lineWidth: 0.5)
            )
            .offset(x: max(0, min(trackWidth, trackWidth * fraction)) - 11)
    }

    /// Subtle visible tick color on the unfilled side of a stepped track.
    private var unfilledTickColor: Color {
        Color(theme.inkColor).opacity(theme.isDark ? 0.30 : 0.32)
    }

    @ViewBuilder
    private func glyphView(_ glyph: Glyph) -> some View {
        switch glyph {
        case let .text(string, size):
            Text(string)
                .font(.system(size: size, design: .serif))
                .foregroundStyle(Color(theme.subColor))
        case let .symbol(name):
            Image(systemName: name)
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(Color(theme.subColor))
        }
    }

    /// The container's subtle fill — the design's
    /// `t.isDark ? rgba(255,255,255,0.05) : rgba(0,0,0,0.04)`.
    private var containerFill: Color {
        theme.isDark
            ? Color.white.opacity(0.05)
            : Color.black.opacity(0.04)
    }

    /// The unfilled track color — the per-theme `sliderTrack` token (Bug #285 /
    /// #1273). The old inline `isDark ? white@0.1 : black@0.1` was a cold
    /// pure-black smudge over the cream panel (~1.25:1); `sliderTrack` is each
    /// theme's `ink` at the design-specified weight (light family @22% → ~1.6:1).
    private var trackColor: Color {
        Color(theme.sliderTrack)
    }
}

#if canImport(UIKit)
/// A pan can fail before it begins, leaving a vertical touch to the enclosing
/// List and sheet. SwiftUI's DragGesture would already have claimed the touch.
private struct SliderTouchSurface: UIViewRepresentable {
    let onDragBegan: () -> Void
    let onMove: (CGFloat) -> Void
    let onReset: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(surface: self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let coordinator = context.coordinator
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.drag(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = coordinator
        // One tap recognizer: waiting for a double tap to fail would delay
        // every single tap, so the coordinator pairs taps itself.
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tap(_:)))
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.surface = self
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var surface: SliderTouchSurface
        private var touchDown = CGPoint.zero
        private var lastTap: SettingsSliderRow.TrackTap?

        init(surface: SliderTouchSurface) { self.surface = surface }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if gestureRecognizer.numberOfTouches == 0 {
                touchDown = touch.location(in: gestureRecognizer.view)
            }
            return true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            // Measured from touch-down: velocity is only the latest sample, and
            // `translation(in:)` can omit the slop that decides the direction.
            let location = pan.location(in: pan.view)
            return SettingsSliderRow.isHorizontalDrag(
                CGPoint(x: location.x - touchDown.x, y: location.y - touchDown.y)
            )
        }

        @objc func drag(_ pan: UIPanGestureRecognizer) {
            if pan.state == .began {
                lastTap = nil
                surface.onDragBegan()
            }
            if pan.state == .began || pan.state == .changed || pan.state == .ended {
                surface.onMove(pan.location(in: pan.view).x)
            }
        }

        @objc func tap(_ recognizer: UITapGestureRecognizer) {
            let tap = SettingsSliderRow.TrackTap(
                time: ProcessInfo.processInfo.systemUptime,
                location: recognizer.location(in: recognizer.view)
            )
            if SettingsSliderRow.isSecondTap(tap, after: lastTap) {
                lastTap = nil
                surface.onReset()
            } else {
                lastTap = tap
                surface.onMove(tap.location.x)
            }
        }
    }
}
#endif
