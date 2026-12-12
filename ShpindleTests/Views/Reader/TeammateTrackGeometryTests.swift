// Teammate marker ticks must sit exactly on the scrubber's position for the
// same fraction (task 0131).
//
// @coordinates-with: TeammateMarkersView.swift, ReaderScrubber.swift

import Testing
import SwiftUI
@testable import Shpindle

@Suite("Teammate track geometry")
struct TeammateTrackGeometryTests {
    @Test("tick x equals fraction times width within 1pt", arguments: [0.0, 0.0009, 0.3892, 0.5, 0.9991, 1.0])
    func tickX(fraction: Double) {
        for width in [250.0, 320.0, 393.0] {
            let x = TeammateTrackGeometry.tickX(fraction: fraction, width: width)
            #expect(abs(x - fraction * width) <= 1)
        }
    }

    @Test("out-of-range fractions clamp inside the bar")
    func clamps() {
        #expect(TeammateTrackGeometry.tickX(fraction: -0.5, width: 300) == 0)
        #expect(TeammateTrackGeometry.tickX(fraction: 2, width: 300) == 300)
        #expect(TeammateTrackGeometry.tickX(fraction: .nan, width: 300) == 0)
    }

    @Test("chip stays fully inside the bar width while the tick keeps its exact x")
    func chipInside() {
        let chip = TeammateTrackGeometry.chipCenterX(fraction: 0.0, width: 300, chipWidth: 16)
        #expect(chip == 8)
        let end = TeammateTrackGeometry.chipCenterX(fraction: 1.0, width: 300, chipWidth: 16)
        #expect(end == 292)
        #expect(TeammateTrackGeometry.chipCenterX(fraction: 0.5, width: 300, chipWidth: 16) == 150)
    }

    @Test("a wide cluster chip stays inside the bar using its real width")
    func wideChipInside() {
        let right = TeammateTrackGeometry.chipCenterX(fraction: 1.0, width: 300, chipWidth: 40)
        #expect(right == 280)
        let left = TeammateTrackGeometry.chipCenterX(fraction: 0.0, width: 300, chipWidth: 40)
        #expect(left == 20)
    }
}
