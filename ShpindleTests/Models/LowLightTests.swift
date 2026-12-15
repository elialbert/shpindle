// Purpose: Task 0152 — the one low-light rule and what is derived from it:
// the dim factor (ends, monotonic, clamped, non-finite), link colours that are
// never brighter than the body text, image opacity, the theme gate, the CSS /
// JS the EPUB page receives, and that a brightness change is paint-only for the
// Readium navigator (no re-layout, so no reload and no page move).
//
// @coordinates-with: Shpindle/Models/LowLight.swift, ReaderThemeV2.swift,
//   ReadiumReaderCoordinator+LowLight.swift

import Testing
import Foundation
import UIKit
import ReadiumNavigator
@testable import Shpindle

@Suite("Low-light rule (task 0152)")
struct LowLightTests {

    private static let grid: [Double] = stride(from: 0.0, through: 1.0, by: 0.01).map { $0 }
    private static let offsets: [Double] = [-1.2, -1, -0.5, 0, 0.5, 1]

    // MARK: - The factor

    @Test func fullBrightnessChangesNothing() {
        #expect(LowLight.factor(screenBrightness: 1) == 1)
        #expect(LowLight.overlayOpacity(factor: LowLight.factor(screenBrightness: 1)) == 0)
    }

    @Test func minimumBrightnessIsRoughlyFortyNinePercent() {
        let minimum = LowLight.factor(screenBrightness: 0)
        #expect(minimum == LowLight.minimumFactor)
        #expect(minimum > 0.48 && minimum < 0.50)
        // Task 0215: ~10% brighter than the old 92/207 minimum; full brightness unchanged.
        #expect(abs(minimum / (92.0 / 207.0) - 1.10) < 0.01)
        #expect(ReaderThemeV2.dark.epubTextRGB(screenBrightness: 0, offset: 0).red == 101)
        #expect(ReaderThemeV2.dark.epubTextRGB(screenBrightness: 1, offset: 0).red == 207)
    }

    /// Task 0215: Eli can still drag below the new default, at least as dark as the old
    /// slider minimum (shade 40 at minimum screen brightness).
    @Test func sliderReachesTheOldDarkestShade() {
        let floor = ReaderThemeV2.minEPUBTextBrightnessOffset
        #expect(ReaderThemeV2.clampedEPUBTextBrightnessOffset(-5) == floor)
        #expect(ReaderThemeV2.clampedEPUBTextBrightnessOffset(5) == 1)
        let darkest = ReaderThemeV2.dark.epubTextRGB(screenBrightness: 0, offset: floor).red
        #expect(darkest <= 40)
        #expect(darkest > 0)
    }

    /// A stored offset is never migrated: it keeps its own step size on the new baseline.
    @Test func storedOffsetKeepsItsStepOnTheNewBaseline() {
        let base = ReaderThemeV2.dark.epubTextRGB(screenBrightness: 0, offset: 0).red
        #expect(ReaderThemeV2.dark.epubTextRGB(screenBrightness: 0, offset: -0.5).red == base - 26)
        #expect(ReaderThemeV2.dark.epubTextRGB(screenBrightness: 0, offset: 0.5).red == base + 20)
    }

    @Test func factorIsMonotonicAcrossTheRange() {
        let values = Self.grid.map { LowLight.factor(screenBrightness: $0) }
        for (lower, higher) in zip(values, values.dropFirst()) {
            #expect(lower < higher)
        }
    }

    @Test(arguments: [(-0.5, 0.0), (-100, 0.0), (1.5, 1.0), (42, 1.0)])
    func outOfRangeBrightnessIsClamped(_ input: Double, _ equivalent: Double) {
        #expect(LowLight.factor(screenBrightness: input) == LowLight.factor(screenBrightness: equivalent))
    }

    @Test(arguments: [Double.nan, .infinity, -.infinity])
    func nonFiniteBrightnessNeverDims(_ input: Double) {
        #expect(LowLight.factor(screenBrightness: input) == 1)
    }

    @Test func overlayOpacityIsSafe() {
        #expect(LowLight.overlayOpacity(factor: .nan) == 0)
        #expect(LowLight.overlayOpacity(factor: -1) == 1)
        #expect(LowLight.overlayOpacity(factor: 2) == 0)
        #expect(abs(LowLight.overlayOpacity(factor: 0.45) - 0.55) < 1e-12)
    }

    @Test func inactiveFactorIsOne() {
        #expect(LowLight.factor(isActive: false, screenBrightness: 0) == 1)
        #expect(LowLight.factor(isActive: true, screenBrightness: 0) == LowLight.minimumFactor)
    }

    /// Body text is the reference curve: the rule reproduces the 0146 shades.
    @Test func bodyTextFollowsTheSameCurve() {
        for brightness in Self.grid {
            let rgb = ReaderThemeV2.dark.epubTextRGB(screenBrightness: brightness, offset: 0)
            let expected = Int((LowLight.fullBrightnessShade * LowLight.factor(screenBrightness: brightness)).rounded())
            #expect(rgb.red == expected && rgb.green == expected && rgb.blue == expected)
        }
    }

    @Test func compensationUndoesTheDimmer() {
        #expect(LowLight.compensated(channel: 101, factor: LowLight.minimumFactor) == 207)
        #expect(LowLight.compensated(channel: 200, factor: 0.5) == 255)
        #expect(LowLight.compensated(channel: 100, factor: 1) == 100)
        #expect(LowLight.compensated(channel: 100, factor: .nan) == 100)
        #expect(LowLight.compensated(channel: 100, factor: 0) == 100)
    }

    // MARK: - Links

    @Test func linksAreNeverBrighterThanBodyTextAtAnyBrightnessOrOffset() {
        for brightness in Self.grid {
            for offset in Self.offsets {
                let text = ReaderThemeV2.dark.epubTextRGB(screenBrightness: brightness, offset: offset)
                let textLuminance = LowLight.relativeLuminance(text)
                for tint in [LowLight.linkTint, LowLight.visitedLinkTint] {
                    let link = LowLight.linkRGB(text: text, tint: tint)
                    #expect(LowLight.relativeLuminance(link) <= textLuminance,
                            "brightness \(brightness) offset \(offset)")
                    #expect(link.red <= text.red && link.green <= text.green && link.blue <= text.blue)
                }
            }
        }
    }

    @Test func linksStayRecognisable() {
        // Tinted away from the grey text, and unvisited differs from visited.
        let text = ReaderThemeV2.dark.epubTextRGB(screenBrightness: 0, offset: 0)
        let link = LowLight.linkRGB(text: text, tint: LowLight.linkTint)
        let visited = LowLight.linkRGB(text: text, tint: LowLight.visitedLinkTint)
        #expect(link.blue - link.red >= 15)
        #expect(link != visited)
    }

    @Test func textOffsetAppliesToLinks() {
        let dimmer = ReaderThemeV2.dark.epubLowLightStyle(screenBrightness: 0.3, offset: -1)
        let brighter = ReaderThemeV2.dark.epubLowLightStyle(screenBrightness: 0.3, offset: 1)
        #expect(dimmer.linkCSS != brighter.linkCSS)
        #expect(dimmer.imageBrightness < brighter.imageBrightness)
    }

    /// Task 0224: images dim by the text's own factor (its shade over the full-brightness
    /// shade), text-brightness offset included, and never brighten past their own colours.
    @Test(arguments: [0.0, 0.3, 0.7, 1.0])
    func imagesDimByTheSameFactorAsTheText(_ brightness: Double) {
        for offset in Self.offsets {
            let style = ReaderThemeV2.dark.epubLowLightStyle(screenBrightness: brightness, offset: offset)
            let text = Double(ReaderThemeV2.dark.epubTextRGB(screenBrightness: brightness, offset: offset).red)
            let expected = min(1, text / LowLight.fullBrightnessShade)
            #expect(abs(style.imageBrightness - expected) < 0.004, "b \(brightness) offset \(offset)")
            #expect(style.imageBrightness <= 1)
        }
        // Full brightness, darker text: images follow it down (a rule applies).
        #expect(ReaderThemeV2.dark.epubLowLightStyle(screenBrightness: 1, offset: -1).imageBrightnessCSS != nil)
        // Brighter text never brightens images.
        #expect(ReaderThemeV2.dark.epubLowLightStyle(screenBrightness: 1, offset: 1).imageBrightnessCSS == nil)
    }

    /// Task 0224: ornaments blend in the Dark theme at every brightness; never elsewhere.
    @Test func ornamentsBlendInDarkOnly() {
        #expect(ReaderThemeV2.dark.epubLowLightStyle(screenBrightness: 1, offset: 0).blendsOrnaments)
        #expect(ReaderThemeV2.dark.epubLowLightStyle(screenBrightness: 0, offset: 0).blendsOrnaments)
        for theme in [ReaderThemeV2.paper, .sepia, .photo] {
            #expect(!theme.epubLowLightStyle(screenBrightness: 0, offset: 0).blendsOrnaments)
        }
    }

    @Test func linkChannelsAreClampedOnBadInput() {
        let link = LowLight.linkRGB(text: (999, -4, 300), tint: (2, 0.5, -1))
        #expect(link == (255, 0, 0))
    }

    // MARK: - EPUB style

    @Test(arguments: [ReaderThemeV2.paper, .sepia, .photo])
    func otherThemesAreUnchanged(_ theme: ReaderThemeV2) {
        #expect(theme.epubLowLightStyle(screenBrightness: 0, offset: 0) == .off)
        #expect(!theme.supportsLowLight)
    }

    @Test func darkImagesDimWithTheFactor() {
        for brightness in [0.0, 0.3, 1.0] {
            let style = ReaderThemeV2.dark.epubLowLightStyle(screenBrightness: brightness, offset: 0)
            #expect(abs(style.imageBrightness - LowLight.factor(screenBrightness: brightness)) < 0.001)
            #expect(style.isActive)
        }
    }

    /// Task 0168: the selection wash and handle tint dim with the screen (Dark only).
    @Test func selectionAccentDimsInLowLight() {
        func rgb(_ c: UIColor) -> [CGFloat] {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c.getRed(&r, green: &g, blue: &b, alpha: &a)
            return [r, g, b]
        }
        let base = rgb(ReaderThemeV2.dark.accentColor)
        #expect(rgb(ReaderThemeV2.dark.selectionAccentColor(screenBrightness: 1)) == base)
        let dim = rgb(ReaderThemeV2.dark.selectionAccentColor(screenBrightness: 0))
        for (d, b) in zip(dim, base) { #expect(abs(d - b * LowLight.minimumFactor) < 0.002) }
        #expect(ReaderThemeV2.dark.selectionCSSColors(screenBrightness: 0).accent
                != ReaderThemeV2.dark.selectionCSSColors.accent)
        #expect(ReaderThemeV2.dark.selectionCSSColors(screenBrightness: 1).accent
                == ReaderThemeV2.dark.selectionCSSColors.accent)
        // Light themes keep their accent at any brightness.
        #expect(rgb(ReaderThemeV2.paper.selectionAccentColor(screenBrightness: 0)) == rgb(ReaderThemeV2.paper.accentColor))
    }

    /// Review r1 #3: no image rule at all at full brightness (or off / bad input).
    @Test func fullBrightnessHasNoImageRule() {
        #expect(ReaderThemeV2.dark.epubLowLightStyle(screenBrightness: 1, offset: 0).imageBrightnessCSS == nil)
        #expect(EPUBLowLightStyle.off.imageBrightnessCSS == nil)
        #expect(EPUBLowLightStyle(linkCSS: "a", visitedLinkCSS: "b", imageBrightness: .nan).imageBrightnessCSS == nil)
        #expect(ReaderThemeV2.dark.epubLowLightStyle(screenBrightness: 0, offset: 0).imageBrightnessCSS == "0.488")
    }

    @MainActor
    @Test func pageScriptCannotBeEscapedByAColour() {
        let hostile = EPUBLowLightStyle(linkCSS: "red');alert(1);('", visitedLinkCSS: "blue", imageBrightness: 0.5)
        let js = EPUBLowLightInjector.applyJS(hostile)
        #expect(!js.contains("alert(1);("))
        #expect(!EPUBLowLightInjector.css.contains("'"))
    }

    /// The gate: a brightness change only changes paint — the Readium
    /// preferences differ in `textColor` alone, which never re-lays out (so
    /// the page neither reloads nor moves); links and images change through
    /// CSS properties, not preferences.
    @Test func brightnessChangeIsPaintOnly() {
        func prefs(_ brightness: Double) -> EPUBPreferences {
            ReadiumEPUBReaderViewModel.epubPreferences(
                theme: .dark, typography: TypographySettings(), calibratedFontSizePt: 18,
                screenBrightness: brightness, textBrightnessOffset: 0)
        }
        for (from, to) in [(1.0, 0.3), (0.3, 0.0), (0.0, 1.0)] {
            var withoutColor = prefs(to)
            withoutColor.textColor = prefs(from).textColor
            #expect(withoutColor == prefs(from))
            #expect(!ReadiumReaderCoordinator.requiresLayoutRefit(from: prefs(from), to: prefs(to)))
        }
    }
}
