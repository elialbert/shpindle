// Purpose: Feature #60 visual-identity v2 — extended theme token set
// (Paper / Sepia / Dark / Photo; Dark is true black on OLED devices) with a 10-accessor surface
// (7 color tokens — bg / paper / ink / sub / rule / accent / chrome —
// + 3 predicates — isDark / hasPaperPattern / usesBackgroundImage)
// consumed by the WI-4+ reader-engine theme injection paths
// (`EPUBReaderContainerView`) and the WI-6+ chrome re-skin.
//
// Token values are pinned to the committed design bundle at
// `dev-docs/designs/shpindle-fidelity-v1/project/shpindle-themes.jsx`, EXCEPT
// the light-family `sub` token (Paper/Sepia), whose WCAG-AA value ink@68% is
// governed by the later design note
// `dev-docs/designs/shpindle-fidelity-v1/project/design-notes/secondary-text-sub-token.md`
// (Feature #84 / #1292) — it supersedes the older bundle's ink@55% for `sub`.
//
// Key decisions:
// - **Strictly additive over `ReaderTheme`.** The existing 3-token
//   enum stays in place; this file extends with 10 accessors and 5
//   themes. WI-4+ migrates call sites one at a time.
// - **Codable migration alias** (custom decoder): existing per-book
//   persisted theme choices stored `ReaderTheme` rawValues
//   ("light" / "sepia" / "dark"). Decoding accepts those legacy
//   strings AND the new names ("paper" / "sepia" / "dark" / "oled"
//   / "photo"). Encoding always emits the NEW name. This preserves
//   read-paths so users don't lose per-book settings on the WI-4
//   cutover; subsequent writes carry the new name forward.
// - **No SwiftData schema bump.** The stored value is a `String`
//   carrying the rawValue; only the set of accepted values changes.
// - **Sub/rule alpha preserved.** Per design, `sub` and `rule` are
//   alpha-blended on top of `ink` — keeping the RGB ink-aligned
//   and using alpha for the dimming. Collapsing to a flat RGB would
//   make these tokens render incorrectly over paper backgrounds.
//
// @coordinates-with: ReaderTheme.swift (3-token predecessor),
//   ReaderSettingsStore.swift (future WI-4+ plumbing),
//   AccentColor.swift (oxblood family, three-stop),
//   `dev-docs/designs/shpindle-fidelity-v1/project/shpindle-themes.jsx`

import Foundation
#if canImport(UIKit)
import UIKit

enum ReaderThemeV2: String, CaseIterable, Sendable {
    case paper
    case sepia
    case dark
    case photo

    /// Default for new users (nothing stored) / unknown legacy values.
    /// Task 0093: dark on a fresh install. Saved values are never rewritten.
    static var `default`: ReaderThemeV2 { .dark }

    /// Task 0096: Dark resolves to the true-black palette on OLED devices.
    static var oled: Bool { DisplayTechnology.isOLED }

    // MARK: - Color tokens (7 of the 10-accessor surface)

    /// Outer page-background tint. `body { background-color: ... }` in EPUB
    /// CSS injection; UIScrollView backgroundColor in TXT/MD.
    var backgroundColor: UIColor { backgroundColor(onOLED: Self.oled) }

    /// `backgroundColor` for an explicit display type (Dark only differs).
    func backgroundColor(onOLED oled: Bool) -> UIColor {
        switch self {
        case .paper: return Self.hex(0xf4, 0xee, 0xe0)
        case .sepia: return Self.hex(0xe6, 0xd6, 0xb6)
        case .dark:  return oled ? Self.hex(0x00, 0x00, 0x00) : Self.hex(0x1a, 0x18, 0x15)
        case .photo: return Self.hex(0x2a, 0x25, 0x20)
        }
    }

    /// Text-container surface — drawn over `backgroundColor` to give the
    /// text-block its own subtle tint (paper-stack effect). Photo theme
    /// uses an alpha-blended overlay over the background image.
    var paperColor: UIColor { paperColor(onOLED: Self.oled) }

    /// `paperColor` for an explicit display type (Dark only differs).
    func paperColor(onOLED oled: Bool) -> UIColor {
        switch self {
        case .paper: return Self.hex(0xfa, 0xf6, 0xea)
        case .sepia: return Self.hex(0xed, 0xdf, 0xc2)
        case .dark:  return oled ? Self.hex(0x05, 0x05, 0x05) : Self.hex(0x21, 0x20, 0x1c)
        case .photo: return Self.hex(0x14, 0x10, 0x0c, alpha: 0.55)
        }
    }

    /// Primary body text.
    ///
    /// Task 0020 (owner-may-flip readability defaults): every theme clears
    /// >= 12:1 WCAG contrast against its background without changing any
    /// background color:
    /// - Paper: #1d1a14 on #f4eee0 (15.0:1)
    /// - Sepia: #221608 on #e6d6b6 (12.4:1, was #3a2913 = 9.7:1)
    /// - Dark:  #e4ded2 on #1a1815 (13.2:1, was #d8d2c5 = 11.8:1)
    /// - OLED:  #d0d0d0 on #000000 (13.6:1, was #b9b6b0 = 10.4:1)
    /// - Photo: #f2ebe0 on #2a2520 (12.8:1, was #e8e0d0 = 11.6:1)
    var inkColor: UIColor { inkColor(onOLED: Self.oled) }

    /// `inkColor` for an explicit display type (Dark only differs).
    func inkColor(onOLED oled: Bool) -> UIColor {
        switch self {
        case .paper: return Self.hex(0x1d, 0x1a, 0x14)
        case .sepia: return Self.hex(0x22, 0x16, 0x08)
        case .dark:  return oled ? Self.hex(0xd0, 0xd0, 0xd0) : Self.hex(0xe4, 0xde, 0xd2)
        case .photo: return Self.hex(0xf2, 0xeb, 0xe0)
        }
    }

    var supportsEPUBTextDimming: Bool { self == .dark }

    /// Task 0152: every low-light dimming (links, images, PDF, chrome) follows
    /// the same theme gate as the body text.
    var supportsLowLight: Bool { supportsEPUBTextDimming }

    private static let nightTextBrighteningScale: Double = 40
    /// Task 0215: fixed at the pre-0215 value (92 - 40) so a stored offset moves the
    /// shade by the same amount as before the baseline rose.
    private static let nightTextDimmingScale: Double = 52
    /// Lowest offset: at minimum brightness it reaches shade ~39, at least as dark
    /// as the pre-0215 slider minimum (92 - 52 = 40).
    static let minEPUBTextBrightnessOffset: Double = -1.2
    static let maxEPUBTextBrightnessOffset: Double = 1

    /// EPUB body ink is independent of the reader chrome palette.
    func epubTextColor(screenBrightness: Double, offset: Double) -> UIColor {
        guard supportsEPUBTextDimming else { return inkColor }
        let channel = epubTextRGB(screenBrightness: screenBrightness, offset: offset).red
        return Self.hex(channel, channel, channel)
    }

    /// 8-bit channels of `epubTextColor` (Dark only; other themes return their ink).
    /// Task 0152: the shade is `LowLight.factor` of the full-brightness shade.
    func epubTextRGB(screenBrightness: Double, offset: Double) -> (red: Int, green: Int, blue: Int) {
        guard supportsEPUBTextDimming else {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            inkColor.getRed(&r, green: &g, blue: &b, alpha: &a)
            return (Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
        }
        let channel = Int(min(255, max(0, epubTextShade(screenBrightness: screenBrightness, offset: offset))).rounded())
        return (channel, channel, channel)
    }

    /// Dark-theme body text shade before rounding: the low-light shade moved by the offset.
    private func epubTextShade(screenBrightness: Double, offset: Double) -> Double {
        let shade = LowLight.fullBrightnessShade * LowLight.factor(screenBrightness: screenBrightness)
        let offset = Self.clampedEPUBTextBrightnessOffset(offset)
        let scale = offset < 0 ? Self.nightTextDimmingScale : Self.nightTextBrighteningScale
        return shade + scale * offset
    }

    /// Task 0152: link colours + image opacity for the EPUB page. Task 0224: images
    /// take the text's own factor (offset included), so they dim exactly as the text does.
    func epubLowLightStyle(screenBrightness: Double, offset: Double) -> EPUBLowLightStyle {
        guard supportsLowLight else { return .off }
        return EPUBLowLightStyle.make(
            isActive: true,
            textFactor: epubTextShade(screenBrightness: screenBrightness, offset: offset) / LowLight.fullBrightnessShade,
            text: epubTextRGB(screenBrightness: screenBrightness, offset: offset))
    }

    static func clampedEPUBTextBrightnessOffset(_ offset: Double) -> Double {
        offset.isFinite ? min(maxEPUBTextBrightnessOffset, max(minEPUBTextBrightnessOffset, offset)) : 0
    }

    /// Secondary text (timestamps, captions, page indicators). Per design
    /// this is `ink` with a per-theme alpha — kept as alpha rather than
    /// pre-blended so it renders correctly over varying paper tints.
    ///
    /// Feature #84 (landed design `secondary-text-sub-token.md`, resolving the
    /// closed needs-design #1292 — the secondary-text facet of Bug #285):
    /// the light family (Paper/Sepia) bumped from ink@55% → **ink@68%** so the
    /// Display-panel secondary chrome (section headers / footers / value
    /// captions) clears WCAG AA 4.5:1 over the cream sheet `#fcf8f0` — Paper
    /// 5.81:1, Sepia 5.97:1. Dark/OLED unchanged (light-family only).
    var subColor: UIColor {
        switch self {
        case .paper: return inkColor.withAlphaComponent(0.68)
        case .sepia: return inkColor.withAlphaComponent(0.68)
        case .dark:  return inkColor.withAlphaComponent(0.5)
        case .photo: return inkColor.withAlphaComponent(0.55)
        }
    }

    /// Hairline dividers (0.5pt). Same RGB-as-ink-plus-alpha pattern as sub.
    var ruleColor: UIColor {
        switch self {
        case .paper: return inkColor.withAlphaComponent(0.12)
        case .sepia: return inkColor.withAlphaComponent(0.15)
        case .dark:  return inkColor.withAlphaComponent(0.12)
        case .photo: return inkColor.withAlphaComponent(0.18)
        }
    }

    /// The Display panel slider's UNFILLED rail. Bug #285 / #1273: the old
    /// inline `isDark ? white@0.1 : black@0.1` computed to ~1.25:1 over the cream
    /// panel (a cold pure-black smudge that "reads as no rail"). Per the landed
    /// design (`dev-docs/designs/.../design-notes/slider-track-rail.md`): light
    /// family = each theme's own `ink` at 22% (inherits the theme's warmth, lifts
    /// the rail to ~1.6:1); dark family keeps its 12% weight (the white-on-dark
    /// rail already reads). Exact design-specified values — not a hand-picked tint.
    var sliderTrack: UIColor {
        switch self {
        case .paper: return inkColor.withAlphaComponent(0.22)
        case .sepia: return inkColor.withAlphaComponent(0.22)
        case .dark:  return inkColor.withAlphaComponent(0.12)
        case .photo: return inkColor.withAlphaComponent(0.12)
        }
    }

    /// The OFF / inactive surface for stand-alone controls — the "Custom
    /// Background" toggle's OFF track and the "Scroll / Paged" segmented
    /// trough on the Reader Display panel. `.tint(accent)` only colors the
    /// ON / selected state; the OFF surface fell through to iOS `.systemFill`
    /// (~1.19:1 over the cream sheet — "no track"). Per the landed design
    /// (`dev-docs/designs/.../design-notes/control-track-token.md`, Bug #298 /
    /// GH #1329): light family = each theme's own `ink` at 30% (~1.9:1 — reads
    /// unmistakably as inactive without rivalling the accent ON-track); dark
    /// family = pure white at 16% (white tracks already read on the dark
    /// sheet). Third ink-derived contrast token after `sliderTrack` (22%) and
    /// `sub` (55%). A visible-extent surface deliberately tuned below 3:1 per
    /// WCAG 1.4.11 (state is carried by the knob position + accent fill).
    var controlTrack: UIColor {
        switch self {
        case .paper, .sepia:       return inkColor.withAlphaComponent(0.30)
        case .dark, .photo: return UIColor(white: 1, alpha: 0.16)
        }
    }

    /// Single restrained accent for chrome (selected pickers, primary
    /// actions, selection emphasis). Three-stop oxblood family per
    /// `AccentColor.swift` — but each theme picks its own stop because
    /// the warm-dark tone needed for OLED differs from the bright
    /// oxblood that reads well over Paper.
    var accentColor: UIColor {
        switch self {
        case .paper: return Self.hex(0x8c, 0x2f, 0x2f)
        case .sepia: return Self.hex(0x7a, 0x3a, 0x1f)
        case .dark:  return Self.hex(0xd6, 0x88, 0x5a)
        case .photo: return Self.hex(0xe8, 0xb4, 0x65)
        }
    }

    /// Toolbar / chrome surface tint — distinct from `backgroundColor`
    /// because chrome floats above the page and needs its own elevation.
    /// Photo theme uses an alpha-blended dark overlay over the background
    /// image so the chrome stays legible without obscuring the photo.
    var chromeColor: UIColor { chromeColor(onOLED: Self.oled) }

    /// `chromeColor` for an explicit display type (Dark only differs).
    func chromeColor(onOLED oled: Bool) -> UIColor {
        switch self {
        case .paper: return Self.hex(0xf7, 0xf1, 0xe3)
        case .sepia: return Self.hex(0xe8, 0xd9, 0xbd)
        case .dark:  return oled ? Self.hex(0x05, 0x05, 0x05) : Self.hex(0x1d, 0x1b, 0x18)
        case .photo: return Self.hex(0x14, 0x10, 0x0c, alpha: 0.7)
        }
    }

    // MARK: - Boolean predicates

    /// Drives `preferredColorScheme` for status-bar tinting and any
    /// system-chrome decisions (e.g., NavigationBar default appearance).
    var isDark: Bool {
        switch self {
        case .paper, .sepia: return false
        case .dark, .photo: return true
        }
    }

    /// True when WI-6+'s chrome composition should overlay a subtle
    /// paper-texture pattern on `paperColor`. Per design, only Paper and
    /// Sepia carry the texture — dark themes use a flat surface.
    var hasPaperPattern: Bool {
        switch self {
        case .paper, .sepia: return true
        case .dark, .photo: return false
        }
    }

    /// True when WI-4 CSS injection should emit a `body { background-image:
    /// url(...) }` rule and WI-6 chrome composition should treat the
    /// background as a user-picked photo (via the WI-4 extension of
    /// `ThemeBackgroundStore`). Photo theme only.
    var usesBackgroundImage: Bool {
        switch self {
        case .photo: return true
        case .paper, .sepia, .dark: return false
        }
    }

    // MARK: - UIColor convenience builder

    /// Builds a UIColor from 8-bit RGB integer triples plus optional alpha.
    /// Keeps the design hex values readable in the switch arms above
    /// without per-color CGFloat division noise.
    private static func hex(
        _ r: Int, _ g: Int, _ b: Int, alpha: CGFloat = 1.0
    ) -> UIColor {
        UIColor(
            red: CGFloat(r) / 255.0,
            green: CGFloat(g) / 255.0,
            blue: CGFloat(b) / 255.0,
            alpha: alpha
        )
    }
}

// MARK: - Codable with legacy-name migration alias

extension ReaderThemeV2: Codable {
    /// Decodes both the new rawValues ("paper" / "sepia" / "dark" / "oled"
    /// / "photo") AND the legacy `ReaderTheme` rawValues ("light" /
    /// "sepia" / "dark") that exist in per-book persisted JSON. The
    /// legacy `"light"` maps to `.paper`; `"sepia"` and `"dark"` are
    /// preserved as-is. Unknown values throw `DecodingError` so callers
    /// can apply their own fallback policy (typically `ReaderThemeV2.default`).
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        // New names.
        case "paper": self = .paper
        case "sepia": self = .sepia
        case "dark":  self = .dark
        // Task 0096: OLED is no longer a theme; the palette follows the device.
        case "oled":  self = .dark
        case "photo": self = .photo
        // Legacy alias — preserves per-book ReaderTheme persistence.
        case "light": self = .paper
        default:
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "Unknown ReaderThemeV2 rawValue: \"\(raw)\""
                )
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(self.rawValue)
    }
}

#endif
