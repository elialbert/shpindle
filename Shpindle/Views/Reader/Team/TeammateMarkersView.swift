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
                // One exact tick per teammate, even when their chips collapse.
                ForEach(Array(marker.ticks.enumerated()), id: \.offset) { _, tick in
                    Rectangle()
                        .fill(Color(hex: TeammateColor.hex(forSlot: tick.colorSlot)))
                        .frame(width: Self.tickWidth, height: tickHeight)
                        .position(
                            x: TeammateTrackGeometry.tickX(fraction: tick.fraction, width: geo.size.width),
                            y: Self.chipRowHeight - 4 + tickHeight / 2)
                }
                MeasuredChip(marker: marker, barWidth: geo.size.width)
                    .frame(width: geo.size.width)
                    .position(x: geo.size.width / 2, y: Self.chipRowHeight / 2)
            }
        }
        .frame(height: Self.chipRowHeight + barHeight)
        .allowsHitTesting(false)
        .accessibilityIdentifier("teammateTrackMarkers")
    }
}

private struct ChipWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// A marker chip that measures its real width (cluster labels like "S+63" are
/// wider than a single initial) and keeps itself inside the bar.
private struct MeasuredChip: View {
    let marker: TeammateMarker
    let barWidth: CGFloat
    @State private var width: CGFloat = 0

    var body: some View {
        let slot = marker.members.first?.colorSlot ?? -1
        TeammateChip(text: marker.label, colorSlot: slot)
            .fixedSize()
            .background(GeometryReader { Color.clear.preference(key: ChipWidthKey.self, value: $0.size.width) })
            .onPreferenceChange(ChipWidthKey.self) { width = $0 }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Teammate \(marker.label) at \(Int((marker.fraction * 100).rounded())) percent")
            .offset(x: offsetX - barWidth / 2)
            .frame(width: barWidth)
    }

    private var offsetX: CGFloat {
        TeammateTrackGeometry.chipCenterX(fraction: marker.fraction, width: barWidth, chipWidth: width)
    }
}

/// Chips for teammates on the page being read.
struct TeammateOnPageChips: View {
    let members: [TeamMember]

    /// VoiceOver label: names the teammate ("Sara is on this page"); a count
    /// for several or when no name is known.
    static func label(for members: [TeamMember]) -> String {
        if members.count == 1 {
            if let name = members[0].username, !name.isEmpty { return "\(name) is on this page" }
            return "1 teammate is on this page"
        }
        return "\(members.count) teammates are on this page"
    }

    var body: some View {
        HStack(spacing: 3) {
            ForEach(members) { TeammateChip(text: $0.initial, colorSlot: $0.colorSlot, size: 15) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.label(for: members))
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
