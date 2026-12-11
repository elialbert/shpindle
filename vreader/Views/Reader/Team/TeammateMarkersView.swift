// Purpose: Teammate initial chips for the reader's bottom chrome (task 0016):
// markers along the progress track and a "reading here" chip row by the
// percent/page label.
//
// @coordinates-with: ReaderBottomChrome.swift, ShpindexTeamPresence.swift

import SwiftUI

/// What the bottom chrome draws for teammates. Empty draws nothing.
struct TeammateChromeState: Equatable {
    var markers: [TeammateMarker] = []
    var onPage: [TeamMember] = []
    var isEmpty: Bool { markers.isEmpty && onPage.isEmpty }
}

struct TeammateChip: View {
    let text: String
    let colorSlot: Int
    var size: CGFloat = 16

    var body: some View {
        Text(text)
            .font(.system(size: size * 0.62, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, text.count > 1 ? 4 : 0)
            .frame(minWidth: size, minHeight: size)
            .background(Capsule().fill(Color(hex: TeammateColor.hex(forSlot: colorSlot))))
            .overlay(Capsule().stroke(Color.white.opacity(0.85), lineWidth: 1))
    }
}

/// Where marker parts sit along the scrubber. The scrubber thumb centres on
/// `width * progress`, so ticks use the same mapping.
enum TeammateTrackGeometry {
    static func tickX(fraction: Double, width: CGFloat) -> CGFloat {
        guard fraction.isFinite else { return 0 }
        return width * CGFloat(min(max(fraction, 0), 1))
    }

    /// The chip is kept inside the bar's width; the tick is not moved.
    static func chipCenterX(fraction: Double, width: CGFloat, chipWidth: CGFloat) -> CGFloat {
        let half = chipWidth / 2
        guard width > chipWidth else { return width / 2 }
        return min(max(tickX(fraction: fraction, width: width), half), width - half)
    }
}

/// Teammate markers for the scrubber row: a thin tick across the bar at the
/// exact position, with the initial chip above it. Everything stays inside
/// this view's frame (chip row on top, tick running down through the bar), so
/// nothing reaches the book text. Ignores touches.
struct TeammateTrackMarkers: View {
    static let chipRowHeight: CGFloat = 18
    static let tickWidth: CGFloat = 1.5
    let markers: [TeammateMarker]
    /// Height of the scrubber row the ticks run through.
    var barHeight: CGFloat = 24

    /// From just under the chip's centre to 8pt past the bar's centre line.
    private var tickHeight: CGFloat { barHeight / 2 + 12 }

    var body: some View {
        GeometryReader { geo in
            ForEach(markers) { marker in
                let color = Color(hex: TeammateColor.hex(forSlot: marker.members.first?.colorSlot ?? -1))
                let tickX = TeammateTrackGeometry.tickX(fraction: marker.fraction, width: geo.size.width)
                Rectangle()
                    .fill(color)
                    .frame(width: Self.tickWidth, height: tickHeight)
                    .position(x: tickX, y: Self.chipRowHeight - 4 + tickHeight / 2)
                TeammateChip(text: marker.label, colorSlot: marker.members.first?.colorSlot ?? -1)
                    .fixedSize()
                    .position(
                        x: TeammateTrackGeometry.chipCenterX(
                            fraction: marker.fraction, width: geo.size.width,
                            chipWidth: marker.label.count > 1 ? 26 : 16),
                        y: Self.chipRowHeight / 2)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Teammate \(marker.label) at \(Int((marker.fraction * 100).rounded())) percent")
            }
        }
        .frame(height: Self.chipRowHeight + barHeight)
        .allowsHitTesting(false)
        .accessibilityIdentifier("teammateTrackMarkers")
    }
}

/// Chips for teammates on the page being read.
struct TeammateOnPageChips: View {
    let members: [TeamMember]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(members) { TeammateChip(text: $0.initial, colorSlot: $0.colorSlot, size: 15) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Teammate on this page")
        .accessibilityIdentifier("teammateOnPageChips")
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255)
    }
}
