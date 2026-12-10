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

/// Initials positioned along the track. Sits above the scrubber, ignoring touches.
struct TeammateTrackMarkers: View {
    let markers: [TeammateMarker]

    var body: some View {
        GeometryReader { geo in
            ForEach(markers) { marker in
                TeammateChip(text: marker.label, colorSlot: marker.members.first?.colorSlot ?? -1)
                    .position(
                        x: 7 + (geo.size.width - 14) * marker.fraction,
                        y: geo.size.height / 2)
                    .accessibilityLabel("Teammate \(marker.label) at \(Int((marker.fraction * 100).rounded())) percent")
            }
        }
        .frame(height: 18)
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
