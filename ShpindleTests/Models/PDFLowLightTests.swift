// Purpose: Task 0170 — the dim a PDF page gets at b0 / b0.3 / b1.0, computed by
// the same function the page's `lowLightDimmed(.overlay)` draws, with the gate
// the PDF container passes (`ReaderThemeV2.supportsLowLight`).
//
// @coordinates-with: LowLight.swift, LowLightDimming.swift, PDFReaderContainerView.swift

import Testing
@testable import Shpindle

@Suite("PDF low light (task 0170)")
struct PDFLowLightTests {
    private func dim(_ theme: ReaderThemeV2, _ brightness: Double) -> Double {
        LowLight.overlayOpacity(isActive: theme.supportsLowLight, screenBrightness: brightness)
    }

    @Test func darkThemePageDimsLikeEPUB() {
        #expect(abs(dim(.dark, 0) - (1 - LowLight.minimumFactor)) < 1e-9)
        #expect(abs(dim(.dark, 0) - 0.5556) < 0.001)
        let mid = 1 - LowLight.factor(screenBrightness: 0.3)
        #expect(abs(dim(.dark, 0.3) - mid) < 1e-9)
        #expect(dim(.dark, 0.3) > 0 && dim(.dark, 0.3) < dim(.dark, 0))
        #expect(dim(.dark, 1.0) == 0)
    }

    @Test func pageShowsAtTheSameShadeAsEPUBText() {
        // Overlay c*(1-a) matches the body-text shade ratio at every level.
        for b in [0.0, 0.3, 0.7, 1.0] {
            let shown = 1 - dim(.dark, b)
            #expect(abs(shown - LowLight.factor(screenBrightness: b)) < 1e-9)
        }
    }

    @Test func otherThemesAndBadInputNeverDim() {
        for theme in ReaderThemeV2.allCases where !theme.supportsLowLight {
            #expect(dim(theme, 0) == 0)
        }
        #expect(dim(.dark, .nan) == 0)
    }
}
