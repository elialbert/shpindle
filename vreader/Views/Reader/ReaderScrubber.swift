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
}

/// The bottom-chrome progress scrubber (Feature #60 WI-6b). Internal so
/// only the reader chrome composes it.
struct ReaderScrubber: View {
    let theme: ReaderThemeV2
    @Binding var progress: Double
    let onSeek: (Double) -> Void
    let discreteSteps: Int?
    let seekPreview: ReaderScrubPreview?
    @GestureState private var isDragging = false

    private var displayedProgress: Double {
        ReadingProgressBar.clampedProgress(seekPreview?.progress ?? progress)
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
                        let resolved = seekValue(at: value.location.x, width: width)
                        if let seekPreview {
                            seekPreview.onDrag(resolved)
                        } else {
                            progress = resolved
                            onSeek(resolved)
                        }
                    }
                    .onEnded { value in
                        guard seekPreview != nil, width > 0 else { return }
                        onSeek(seekValue(at: value.location.x, width: width))
                    }
            )
        }
        .frame(height: 24)
        .onChange(of: isDragging) { _, dragging in
            // Gesture state also resets when the drag is interrupted.
            if !dragging { seekPreview?.onDrag(nil) }
        }
        .accessibilityElement()
        .accessibilityLabel("Reading progress scrubber")
        .accessibilityValue(seekPreview?.label(displayedProgress)
            ?? ReadingProgressBar.formatLabel(progress: displayedProgress, label: nil))
        .accessibilityIdentifier("readingProgressScrubber")
    }

    private func seekValue(at x: CGFloat, width: CGFloat) -> Double {
        ReadingProgressBar.resolveSeekValue(x / width, discreteSteps: discreteSteps)
    }
}
