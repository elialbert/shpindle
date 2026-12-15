// Purpose: Task 0152 — the one low-light rule. When the screen is dim, the
// whole app dims with it, following the same curve the EPUB body text has used
// since task 0146 (`ReaderThemeV2.epubTextColor`): no change at full
// brightness, ~0.49 at minimum (0.444 before 0215), eased so most of the drop happens near the
// bottom of the range.
//
// Key decisions:
// - Pure, Foundation-only arithmetic so it is unit tested without UIKit state.
// - Everything else is derived from `factor`: the EPUB text shade, link colours,
//   image opacity, and the overlay / multiply that dims chrome, PDF pages and
//   the library. No per-view numbers.
// - Dark reader theme / dark app appearance only (owner may flip): Paper, Sepia
//   and Photo are unchanged.
//
// @coordinates-with: ReaderThemeV2.swift (epubTextColor), LowLightDimming.swift
//   (SwiftUI modifiers + live brightness), ReadiumReaderCoordinator+LowLight.swift

import Foundation

enum LowLight {
    /// Dark-theme body text channel at full screen brightness (#cfcfcf).
    static let fullBrightnessShade: Double = 207
    /// Dark-theme body text channel at minimum screen brightness (#656565).
    /// Task 0215: was 92 (#5c5c5c); ~10% brighter so dim-room text reads easier.
    static let minimumBrightnessShade: Double = 101
    /// The shade before 0215 (#5c5c5c); the slider can still reach below it.
    static let previousMinimumBrightnessShade: Double = 92

    /// The dim factor at zero brightness (~0.488).
    static var minimumFactor: Double { minimumBrightnessShade / fullBrightnessShade }

    /// Clamps a screen brightness to 0...1; non-finite reads as full brightness
    /// (never dim on garbage input).
    static func clampedBrightness(_ brightness: Double) -> Double {
        brightness.isFinite ? min(1, max(0, brightness)) : 1
    }

    /// Dim factor for a screen brightness: 1 at full brightness, `minimumFactor`
    /// at zero, monotonic in between (ease-out: b * (2 - b)).
    static func factor(screenBrightness: Double) -> Double {
        let b = clampedBrightness(screenBrightness)
        let range = fullBrightnessShade - minimumBrightnessShade
        return (minimumBrightnessShade + range * b * (2 - b)) / fullBrightnessShade
    }

    /// The factor when low-light dimming applies at all, else 1.
    static func factor(isActive: Bool, screenBrightness: Double) -> Double {
        isActive ? factor(screenBrightness: screenBrightness) : 1
    }

    /// Opacity of a black layer drawn over a surface so it shows at `factor`
    /// of its brightness (c * (1 - a) == c * factor).
    static func overlayOpacity(factor: Double) -> Double {
        guard factor.isFinite else { return 0 }
        return 1 - min(1, max(0, factor))
    }

    /// The black layer's opacity for a surface (PDF page, sheet, library) under the
    /// rule: the one number `lowLightDimmed(.overlay)` draws. 0 when inactive or at
    /// full brightness.
    static func overlayOpacity(isActive: Bool, screenBrightness: Double) -> Double {
        overlayOpacity(factor: factor(isActive: isActive, screenBrightness: screenBrightness))
    }

    /// The channel to draw under a `factor` dimmer so it shows as `channel`
    /// (e.g. a text sample inside a dimmed sheet). Clamped to 0...255.
    static func compensated(channel: Int, factor: Double) -> Int {
        guard factor.isFinite, factor > 0 else { return min(255, max(0, channel)) }
        return Int(min(255, max(0, Double(channel) / min(1, factor))).rounded())
    }

    /// Task 0157: a colour drawn by the app (ink) as it shows under `factor`.
    /// Display only: the stored colour is never changed. Channels are 0...1;
    /// a factor above 1 or a bad one leaves the colour alone.
    static func dimmed(
        _ rgb: (red: Double, green: Double, blue: Double), factor: Double
    ) -> (red: Double, green: Double, blue: Double) {
        let f = factor.isFinite ? min(1, max(0, factor)) : 1
        return (rgb.red * f, rgb.green * f, rgb.blue * f)
    }

    // MARK: - EPUB links


    /// Per-channel tint for unvisited links: a cool blue-grey. Every channel is
    /// <= 1, so a link is never brighter than the text it is derived from.
    static let linkTint: (red: Double, green: Double, blue: Double) = (0.74, 0.84, 1.0)
    /// Per-channel tint for visited links: a violet-grey, told apart from `linkTint`.
    static let visitedLinkTint: (red: Double, green: Double, blue: Double) = (0.86, 0.74, 1.0)

    /// 8-bit RGB for a link drawn next to body text of colour `text`.
    static func linkRGB(
        text: (red: Int, green: Int, blue: Int),
        tint: (red: Double, green: Double, blue: Double) = linkTint
    ) -> (red: Int, green: Int, blue: Int) {
        func channel(_ value: Int, _ scale: Double) -> Int {
            let clamped = min(255, max(0, value))
            return Int((Double(clamped) * min(1, max(0, scale))).rounded(.down))
        }
        return (channel(text.red, tint.red), channel(text.green, tint.green), channel(text.blue, tint.blue))
    }

    /// WCAG relative luminance of an 8-bit sRGB colour.
    static func relativeLuminance(_ rgb: (red: Int, green: Int, blue: Int)) -> Double {
        func linear(_ value: Int) -> Double {
            let c = Double(min(255, max(0, value))) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.red) + 0.7152 * linear(rgb.green) + 0.0722 * linear(rgb.blue)
    }
}

/// Task 0152: what the EPUB page needs beyond the body text colour — link
/// colours and image opacity — as CSS values. `nil` link colours mean the
/// rule is off (non-Dark theme): the page keeps Readium's own styling.
struct EPUBLowLightStyle: Equatable, Sendable {
    let linkCSS: String?
    let visitedLinkCSS: String?
    /// 0...1, applied as `filter: brightness()` to images, SVG and video, so a
    /// publisher's own opacity is kept (review r1 #3).
    let imageBrightness: Double

    static let off = EPUBLowLightStyle(linkCSS: nil, visitedLinkCSS: nil, imageBrightness: 1)

    var isActive: Bool { linkCSS != nil }

    /// Task 0224: in the Dark theme, small light images (ornaments, dividers) are also
    /// inverted onto the dark page; large images and covers only dim. Same gate as the rest.
    var blendsOrnaments: Bool {
        #if DEBUG
        if Self.debugNoBlend { return false }
        #endif
        return isActive
    }

    #if DEBUG
    /// Screenshot capture only (`LowLightScreenshotTests`): the page as before task 0224.
    static let debugNoBlend = ProcessInfo.processInfo.arguments.contains("--low-light-no-blend")
    #endif

    /// `text` is the body text colour already computed for this brightness and
    /// offset (so the offset applies to links too). `textFactor` is that colour's
    /// shade over the full-brightness shade, unrounded: task 0224 dims images by
    /// the same factor as the text, text-brightness offset included (never above 1).
    static func make(
        isActive: Bool, textFactor: Double, text: (red: Int, green: Int, blue: Int)
    ) -> EPUBLowLightStyle {
        guard isActive else { return .off }
        let link = LowLight.linkRGB(text: text, tint: LowLight.linkTint)
        let visited = LowLight.linkRGB(text: text, tint: LowLight.visitedLinkTint)
        let factor = textFactor.isFinite ? min(1, max(0, textFactor)) : 1
        let brightness = (factor * 1000).rounded() / 1000
        return EPUBLowLightStyle(
            linkCSS: cssRGB(link), visitedLinkCSS: cssRGB(visited), imageBrightness: brightness)
    }

    /// Brightness as a CSS number (3 decimals, `.` separator regardless of
    /// locale), or nil when images are not dimmed at all (full brightness, off,
    /// bad input): then no image rule applies.
    var imageBrightnessCSS: String? {
        guard imageBrightness.isFinite else { return nil }
        let value = min(1, max(0, imageBrightness))
        let text = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
        return text == "1.000" ? nil : text
    }

    private static func cssRGB(_ rgb: (red: Int, green: Int, blue: Int)) -> String {
        "rgb(\(rgb.red),\(rgb.green),\(rgb.blue))"
    }
}
