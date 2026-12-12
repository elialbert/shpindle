// Purpose: 0157 - displayed highlight and ink colours across the brightness
// range. Stored colours never change; only the displayed value is scaled.

import Testing
import SwiftUI
import UIKit
@testable import Shpindle

struct LowLightHighlightColorTests {
    private func components(_ color: Color) -> (Double, Double, Double) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return (Double(r), Double(g), Double(b))
    }

    @Test func dimmedScalesAndClamps() {
        let c = LowLight.dimmed((red: 1, green: 0.5, blue: 0), factor: 0.5)
        #expect(c.red == 0.5 && c.green == 0.25 && c.blue == 0)
        #expect(LowLight.dimmed((1, 1, 1), factor: 2).red == 1)
        #expect(LowLight.dimmed((1, 1, 1), factor: -1).red == 0)
        #expect(LowLight.dimmed((1, 1, 1), factor: .nan).red == 1)
    }

    @Test func inkColourDimsMonotonicallyAcrossBrightness() {
        var last = Double.infinity
        for level in stride(from: 1.0, through: 0.0, by: -0.25) {
            let f = LowLight.factor(isActive: true, screenBrightness: level)
            let (r, _, _) = components(InkHighlightColor.swiftUIColor(for: "#FF3B30", lowLightFactor: f))
            #expect(r <= last + 1e-6)
            last = r
        }
        let full = components(InkHighlightColor.swiftUIColor(for: "#FF3B30", lowLightFactor: 1))
        let plain = components(InkHighlightColor.swiftUIColor(for: "#FF3B30"))
        #expect(full == plain)
    }

    @Test func otherThemesAreNotDimmed() {
        for theme in ReaderThemeV2.allCases where !theme.supportsLowLight {
            #expect(LowLight.factor(isActive: theme.supportsLowLight, screenBrightness: 0) == 1)
        }
    }

    @Test func swatchesStayDistinctAtBrightnessZero() {
        let f = LowLight.factor(isActive: true, screenBrightness: 0)
        let swatches = NamedHighlightColor.allCases.map { c -> (Double, Double, Double) in
            let hex = c.hex.dropFirst()
            let v = Int(hex, radix: 16) ?? 0
            let rgb = (red: Double((v >> 16) & 255) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255)
            let d = LowLight.dimmed(rgb, factor: f)
            return (d.red, d.green, d.blue)
        }
        for i in swatches.indices {
            for j in swatches.indices where j > i {
                let a = swatches[i], b = swatches[j]
                let dist = abs(a.0 - b.0) + abs(a.1 - b.1) + abs(a.2 - b.2)
                #expect(dist > 0.05)
            }
        }
    }
}
