// Purpose: Feature #60 WI-6b — the bottom-chrome progress scrubber. A 3 pt
// track with an accent fill and a 14 pt draggable thumb, matching the
// design. Clamp + discrete-step snapping reuse `ReadingProgressBar`'s
// tested statics so WI-6b does not re-derive that logic. Split out of
// ReaderBottomChrome.swift for the ~300-line file budget (feature #101
// Gate-4 r2).
//
// @coordinates-with: ReaderBottomChrome.swift, ReadingProgressBar.swift,
//   ReaderThemeV2.swift

import SwiftUI

/// Readout and drag updates supplied by readers that seek on release.
struct ReaderScrubPreview {
    let progress: Double?
    let label: (Double) -> String
    let onDrag: (Double?) -> Void

    /// The chrome re-renders on every published value, so publish only when
    /// the readout changes; the scrubber tracks the finger locally. A
    /// stepped scrubber (PDF pages) publishes each new step: its readout is
    /// the page, which can change within one percent.
    static func shouldPublish(_ new: Double, previous: Double?, stepped: Bool = false) -> Bool {
        guard let previous else { return true }
        if stepped { return new != previous }
        return (new * 100).rounded() != (previous * 100).rounded()
    }
}

/// Task 0114: the drag preview, held outside the reader host's own state.
/// Only the chrome view that reads `progress` re-renders on a drag tick.
@MainActor @Observable
final class ReaderScrubPreviewModel {
    var progress: Double?
}

/// Task 0114: one perf-log sample (`scrubberDrag`) per scrubber drag, from the
/// first tick to release. It records the drag ticks, the jumps the scrubber
/// asked for (`onSeek` calls) and, in DEBUG builds, how many times a reader
/// host's body was evaluated meanwhile. Counts, not milliseconds, despite
/// living in `phasesMs`.
@MainActor
enum ReaderScrubDragTrace {
    private static var trace: ReaderPerformance?
    private static var ticks = 0
    private static var jumps = 0
    private static var hostBodies = 0

    static func tick() {
        if trace == nil {
            trace = ReaderPerformance(.scrubberDrag)
            ticks = 0
            jumps = 0
            hostBodies = 0
        }
        ticks += 1
    }

    static func seekRequested() {
        if trace != nil { jumps += 1 }
    }

    #if DEBUG
    /// Called from reader host bodies (`let _ = …`).
    static func hostBodyEvaluated() {
        if trace != nil { hostBodies += 1 }
    }
    #endif

    static func end() {
        guard let trace else { return }
        self.trace = nil
        var counts = ["ticks": Double(ticks), "jumps": Double(jumps)]
        #if DEBUG
        counts["hostBodies"] = Double(hostBodies)
        #endif
        trace.record(counts)
        trace.finish()
    }
}

/// The bottom-chrome progress scrubber (Feature #60 WI-6b). Internal so
/// only the reader chrome composes it.
struct ReaderScrubber: View {
    let theme: ReaderThemeV2
    @Binding var progress: Double
    let onSeek: (Double) -> Void
    let discreteSteps: Int?
    let seekPreview: ReaderScrubPreview?
    /// Task 0078: spoken value for readers without a `seekPreview` (PDF).
    var valueLabel: ((Double) -> String)? = nil
    @GestureState private var isDragging = false
    /// Finger position during a preview drag; only this view re-renders per tick.
    @State private var localDrag: Double?
    @State private var lastPublished: Double?

    private var displayedProgress: Double {
        ReadingProgressBar.clampedProgress(localDrag ?? seekPreview?.progress ?? progress)
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let clamped = displayedProgress
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color(theme.ruleColor))
                    .frame(height: 3)
                Capsule()
                    .fill(Color(theme.accentColor))
                    .frame(width: max(0, width * clamped), height: 3)
                Circle()
                    .fill(Color(theme.accentColor))
                    .frame(width: 14, height: 14)
                    .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
                    .offset(x: width * clamped - 7)
            }
            .frame(height: 24)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isDragging) { _, dragging, _ in
                        dragging = seekPreview != nil
                    }
                    .onChanged { value in
                        guard width > 0 else { return }
                        ReaderScrubDragTrace.tick()
                        let resolved = seekValue(at: value.location.x, width: width)
                        if let seekPreview {
                            localDrag = resolved
                            if ReaderScrubPreview.shouldPublish(
                                resolved, previous: lastPublished, stepped: discreteSteps != nil
                            ) {
                                lastPublished = resolved
                                seekPreview.onDrag(resolved)
                            }
                        } else {
                            progress = resolved
                            ReaderScrubDragTrace.seekRequested()
                            onSeek(resolved)
                        }
                    }
                    .onEnded { value in
                        defer { ReaderScrubDragTrace.end() }
                        guard seekPreview != nil, width > 0 else { return }
                        localDrag = nil
                        lastPublished = nil
                        ReaderScrubDragTrace.seekRequested()
                        onSeek(seekValue(at: value.location.x, width: width))
                    }
            )
        }
        .frame(height: 24)
        .onChange(of: isDragging) { _, dragging in
            // Gesture state also resets when the drag is interrupted.
            if !dragging {
                ReaderScrubDragTrace.end()
                localDrag = nil
                lastPublished = nil
                seekPreview?.onDrag(nil)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Reading progress scrubber")
        .accessibilityValue(seekPreview?.label(displayedProgress)
            ?? valueLabel?(displayedProgress)
            ?? ReadingProgressBar.formatLabel(progress: displayedProgress, label: nil))
        .accessibilityIdentifier("readingProgressScrubber")
        .accessibilityAdjustableAction { direction in
            let next: Double
            switch direction {
            case .increment: next = Self.adjustedProgress(displayedProgress, steps: discreteSteps, forward: true)
            case .decrement: next = Self.adjustedProgress(displayedProgress, steps: discreteSteps, forward: false)
            @unknown default: return
            }
            progress = next
            ReaderScrubDragTrace.seekRequested()
            onSeek(next)
            ReaderScrubDragTrace.end()
        }
    }

    /// VoiceOver swipe up/down: one page for a stepped scrubber, else 1%.
    static func adjustedProgress(_ current: Double, steps: Int?, forward: Bool) -> Double {
        let step = steps.map { 1 / Double(max($0 - 1, 1)) } ?? 0.01
        return ReadingProgressBar.clampedProgress(current + (forward ? step : -step))
    }

    private func seekValue(at x: CGFloat, width: CGFloat) -> Double {
        ReadingProgressBar.resolveSeekValue(x / width, discreteSteps: discreteSteps)
    }
}
