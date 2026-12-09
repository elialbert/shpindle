// Purpose: Feature #42 Phase 1 WI-7 — unit tests for the FULL Readium
// `EPUBPreferences` mapping that translates vreader's existing reader settings
// (`ReaderThemeV2` + `TypographySettings` + `EPUBLayoutPreference`) into the
// preferences the Readium navigator applies live. Pure mapping — no render —
// so it pins every translation branch (theme → Readium Theme base + explicit
// colors, fontSize pt → multiplier, lineHeight, fontFamily, publisherStyles,
// scroll, pageMargins) and the determinism invariant.
//
// The live re-submit (host reads settings → recompute → submitPreferences) is
// exercised by device verification, not here — this file pins the pure seam.
//
// @coordinates-with vreader/ViewModels/ReadiumEPUBReaderViewModel+Mapping.swift,
//   vreader/Models/ReaderThemeV2.swift, vreader/Models/TypographySettings.swift

import Testing
import Foundation
import UIKit
import ReadiumShared
import ReadiumNavigator
@testable import vreader

@Suite("ReadiumEPUBReaderViewModel preferences mapping (WI-7)")
struct ReadiumEPUBPreferencesMappingTests {

    // MARK: - Helpers

    /// Drives the pure mapping. `calibratedFontSizePt` defaults to the raw
    /// `typography.fontSize` so the fontSize→multiplier math (18→1.0, 36→2.0) is
    /// asserted directly on the mapping; the host's `.epub`-calibration of that
    /// input is the host's concern (Gate-4 round-1 — verified at the call site).
    private func prefs(
        theme: ReaderThemeV2 = .paper,
        typography: TypographySettings = TypographySettings(),
        screenBrightness: Double = 1,
        textBrightnessOffset: Double = 0
    ) -> EPUBPreferences {
        ReadiumEPUBReaderViewModel.epubPreferences(
            theme: theme, typography: typography,
            calibratedFontSizePt: typography.fontSize,
            screenBrightness: screenBrightness,
            textBrightnessOffset: textBrightnessOffset
        )
    }

    @Test(arguments: [
        (-0.1, 92), (0.0, 92), (0.1, 114), (0.25, 142), (0.5, 178),
        (0.75, 200), (1.0, 207), (1.1, 207), (Double.nan, 207),
    ])
    func nightTextFollowsScreenBrightness(_ brightness: Double, _ gray: Int) {
        let expected = Color(rawValue: gray * 0x010101)
        #expect(prefs(theme: .dark, screenBrightness: brightness).textColor == expected)
        #expect(prefs(theme: .oled, screenBrightness: brightness).textColor == expected)
    }

    @Test(arguments: [
        (-2.0, 126), (-0.5, 152), (0.0, 178), (0.5, 198),
        (2.0, 218), (Double.infinity, 178),
    ])
    func manualOffsetAdjustsAutomaticInk(_ offset: Double, _ gray: Int) {
        let expected = Color(rawValue: gray * 0x010101)
        let adjusted = prefs(theme: .dark, screenBrightness: 0.5, textBrightnessOffset: offset)
        #expect(adjusted.textColor == expected)
        var automatic = prefs(theme: .dark, screenBrightness: 0.5)
        automatic.textColor = adjusted.textColor
        #expect(adjusted == automatic)
    }

    @Test(arguments: [ReaderThemeV2.dark, .oled])
    func darkestManualValueStillReachesGray40(_ theme: ReaderThemeV2) {
        let expected = Color(rawValue: 40 * 0x010101)
        #expect(prefs(theme: theme, screenBrightness: 0, textBrightnessOffset: -1).textColor == expected)
    }

    @Test(arguments: [ReaderThemeV2.paper, .sepia, .photo])
    func otherThemesKeepTheirInk(_ theme: ReaderThemeV2) {
        let adjusted = prefs(theme: theme, screenBrightness: 0, textBrightnessOffset: -1)
        #expect(adjusted.textColor == Color(uiColor: theme.inkColor))
    }

    @Test func onlyLayoutPreferenceChangesRequireRefitting() {
        let dark = prefs(theme: .dark)
        let dimmed = prefs(theme: .dark, screenBrightness: 0)
        let paper = prefs(theme: .paper)
        let larger = prefs(theme: .dark, typography: TypographySettings(fontSize: 24))
        #expect(!ReadiumReaderCoordinator.requiresLayoutRefit(from: dark, to: dimmed))
        #expect(!ReadiumReaderCoordinator.requiresLayoutRefit(from: dark, to: paper))
        #expect(ReadiumReaderCoordinator.requiresLayoutRefit(from: dark, to: larger))
    }

    @Test func onlyReflowableLayoutRestoresThePlaceAfterPreferenceChange() {
        #expect(ReadiumReaderCoordinator.restoresPlaceAfterPreferenceChange(layout: .reflowable))
        #expect(!ReadiumReaderCoordinator.restoresPlaceAfterPreferenceChange(layout: .fixed))
    }

    @Test func defaultProseUsesParagraphSpacingAndNormalTracking() {
        let p = prefs()
        #expect(p.paragraphSpacing == 0.5)
        #expect(p.paragraphIndent == 0)
        #expect(p.letterSpacing == nil)
        #expect(p.wordSpacing == 0)
    }

    // MARK: - Theme → Readium Theme base + explicit colors

    // `ReadiumNavigator.Theme` is not `Sendable`, so it can't be a parameterized
    // test argument — assert each base via its Sendable `rawValue` String.
    @Test(arguments: [
        (ReaderThemeV2.paper, "light"),
        (ReaderThemeV2.sepia, "sepia"),
        (ReaderThemeV2.dark,  "dark"),
        (ReaderThemeV2.oled,  "dark"),
        (ReaderThemeV2.photo, "dark"),
    ])
    func theme_mapsToReadiumBase(_ vTheme: ReaderThemeV2, _ expectedRaw: String) {
        #expect(prefs(theme: vTheme).theme?.rawValue == expectedRaw)
    }

    // Task 0004: Kindle-like defaults justify body text (both Latin and CJK)
    // paired with hyphenation so Latin text flows cleanly without wide gaps.
    @Test func textAlign_justifiesForLatinContent() {
        #expect(prefs().textAlign == .justify)
    }

    @Test func textAlign_justifiesForCJKContent() {
        let p = ReadiumEPUBReaderViewModel.epubPreferences(
            theme: .paper, typography: TypographySettings(),
            calibratedFontSizePt: 18, isCJKContent: true)
        #expect(p.textAlign == .justify)
    }

    // Bug #336: the CJK-language predicate driving the justify gate.
    @Test(arguments: [
        ("zh", true), ("zh-Hans", true), ("zh-TW", true), ("ja", true),
        ("ja-JP", true), ("ko", true), ("KO", true),
        ("en", false), ("en-US", false), ("fr", false), ("", false),
        ("und", false),  // conversions now thread the REAL language;
                         // a residual "und" (no source language) stays ragged
    ])
    func isCJKLanguage_table(_ tag: String, _ expected: Bool) {
        #expect(ReadiumEPUBReaderViewModel.isCJKLanguage(tag) == expected)
    }

    @Test func isCJKLanguage_nilIsFalse() {
        #expect(ReadiumEPUBReaderViewModel.isCJKLanguage(nil) == false)
    }

    // Bug #336: justified Latin text without hyphenation stretches inter-word
    // spaces ("body's␣␣␣␣chemistry"). Enable Readium hyphenation explicitly so
    // long lines break at hyphenation points instead of gapping — #95 relied on
    // an "auto" assumption that didn't hold.
    @Test func hyphensEnabledToPreventGappyJustification() {
        #expect(prefs().hyphens == true)
    }

    @Test(arguments: [
        ReaderThemeV2.paper, .sepia, .dark, .oled, .photo,
    ])
    func theme_setsExplicitBackgroundAndTextColor(_ vTheme: ReaderThemeV2) {
        let p = prefs(theme: vTheme)
        // Every theme carries vreader's exact bg/ink so Readium's 3 base
        // themes don't flatten oled/photo/paper into generic light/dark.
        #expect(p.backgroundColor != nil)
        #expect(p.textColor != nil)
        #expect(p.backgroundColor == Color(uiColor: vTheme.backgroundColor))
        let ink = vTheme.supportsEPUBTextDimming
            ? UIColor(white: 207.0 / 255, alpha: 1)
            : vTheme.inkColor
        #expect(p.textColor == Color(uiColor: ink))
    }

    /// OLED pure-black is the case Readium's `.dark` (#000000) happens to match,
    /// but paper's warm tint and photo's overlay do NOT — assert the explicit
    /// color is the vreader shade, not the Readium base default.
    @Test func theme_oledBackgroundIsPureBlack() {
        let p = prefs(theme: .oled)
        #expect(p.backgroundColor == Color(uiColor: ReaderThemeV2.oled.backgroundColor))
    }

    @Test func theme_paperBackgroundIsWarmTint_notReadiumWhite() {
        let p = prefs(theme: .paper)
        // Readium `.light` background is #FFFFFF; vreader paper is #f4eee0.
        #expect(p.backgroundColor == Color(uiColor: ReaderThemeV2.paper.backgroundColor))
        #expect(p.backgroundColor != Color(hex: "#FFFFFF"))
    }

    // MARK: - fontSize pt → Readium multiplier (base 18pt = 1.0)

    @Test func fontSize_defaultEighteen_mapsToOne() {
        let p = prefs(typography: TypographySettings(fontSize: 18))
        #expect(p.fontSize == 1.0)
    }

    @Test func fontSize_thirtySix_mapsToTwo() {
        let p = prefs(typography: TypographySettings(fontSize: 36))
        #expect(p.fontSize == 2.0)
    }

    @Test func fontSize_minTwelve_isFinitePositiveBelowOne() {
        let p = prefs(typography: TypographySettings(fontSize: 12))
        let fs = try! #require(p.fontSize)
        #expect(fs > 0)
        #expect(fs.isFinite)
        #expect(fs < 1.0)
        #expect(fs == 12.0 / 18.0)
    }

    @Test func fontSize_maxSixtyFour_isFinitePositiveAboveOne() {
        let p = prefs(typography: TypographySettings(fontSize: 64))
        let fs = try! #require(p.fontSize)
        #expect(fs > 1.0)
        #expect(fs.isFinite)
        #expect(fs == 64.0 / 18.0)
    }

    /// Gate-4 round-1: the multiplier is computed from the CALIBRATED `.epub`
    /// size the host feeds (not the raw unified pt). The legacy EPUB engine
    /// renders through `FontSizeCalibrator.calibratedSize(forUnified:target:.epub)`,
    /// so feeding the same calibrated value keeps perceived size consistent
    /// across engines.
    ///
    /// Bug #280: the `.epub` multiplier is now `1.0` (sim-measured cap-height
    /// parity with TXT — see `FontSizeCalibration.swift`), so at the 18pt
    /// default the calibrated value is 18 and the Readium relative multiplier
    /// is exactly 1.0. The invariant under test is that the mapping consumes
    /// the calibrated input (`fs == calibrated / 18`), not that the multiplier
    /// exceeds 1.0 (which only held under the un-verified 1.12 estimate).
    @Test func fontSize_usesCalibratedInput_notRawUnified() {
        let calibrated = FontSizeCalibrator().calibratedSize(forUnified: 18, target: .epub)
        let p = ReadiumEPUBReaderViewModel.epubPreferences(
            theme: .paper, typography: TypographySettings(fontSize: 18),
            calibratedFontSizePt: calibrated
        )
        let fs = try! #require(p.fontSize)
        #expect(fs == Double(calibrated / 18.0))
        // The calibrated `.epub` value never drops below the raw unified value
        // (the multiplier is >= 1.0), so the relative multiplier is >= 1.0.
        #expect(fs >= 1.0)
    }

    // MARK: - lineHeight = lineSpacing multiplier

    @Test(arguments: [1.0, 1.4, 2.0])
    func lineHeight_matchesLineSpacing(_ spacing: Double) {
        let p = prefs(typography: TypographySettings(lineSpacing: CGFloat(spacing)))
        #expect(p.lineHeight == spacing)
    }

    // MARK: - fontFamily mapping

    @Test func fontFamily_literata_isReadiumLiterata() {
        let p = prefs(typography: TypographySettings(fontFamily: .literata))
        #expect(p.fontFamily == .literata)
        #expect(p.fontFamily?.rawValue == "Literata")
    }

    @Test func defaultTypography_appliesLiterataAndKindleDefaults() {
        let p = prefs()
        #expect(p.fontFamily == .literata)
        #expect(p.textAlign == .justify)
        #expect(p.hyphens == true)
        #expect(p.lineHeight == 1.5)
        #expect(p.pageMargins == ReadiumEPUBReaderViewModel.defaultPageMargins)
        #expect(p.scroll == false)
        #expect(p.publisherStyles == false)
    }

    @Test func explicitCJKSpacingAppliesToCJKContent() {
        let typography = TypographySettings(cjkSpacing: true)
        let cjk = ReadiumEPUBReaderViewModel.epubPreferences(
            theme: .paper, typography: typography, calibratedFontSizePt: 17, isCJKContent: true
        )
        #expect(cjk.letterSpacing == 0.1)
        #expect(prefs(typography: typography).letterSpacing == nil)
    }

    @Test func defaultCJKTypographyPreservesNativeParagraphTreatment() {
        let cjk = ReadiumEPUBReaderViewModel.epubPreferences(
            theme: .paper, typography: TypographySettings(), calibratedFontSizePt: 17, isCJKContent: true
        )
        #expect(cjk.letterSpacing == nil)
        #expect(cjk.wordSpacing == nil)
        #expect(cjk.paragraphIndent == nil)
        #expect(cjk.paragraphSpacing == nil)
    }

    @Test func fontFamily_system_isSansSerif() {
        // .system → .sansSerif (Gate-4 round-1): with publisherStyles=false a nil
        // family would fall back to Readium's old-style serif, not vreader's SF.
        #expect(prefs(typography: TypographySettings(fontFamily: .system)).fontFamily == .sansSerif)
    }

    @Test func fontFamily_serif_isReadiumSerif() {
        #expect(prefs(typography: TypographySettings(fontFamily: .serif)).fontFamily == .serif)
    }

    @Test func fontFamily_monospace_isReadiumMonospace() {
        #expect(prefs(typography: TypographySettings(fontFamily: .monospace)).fontFamily == .monospace)
    }

    /// Phase-1 spike decision: bundled custom faces map to the closest Readium
    /// generic class (Source Serif 4 → serif, Inter → sans-serif) rather than
    /// registering the .otf with the navigator. Documented follow-up.
    @Test func fontFamily_sourceSerif4_mapsToSerif() {
        #expect(prefs(typography: TypographySettings(fontFamily: .sourceSerif4)).fontFamily == .serif)
    }

    @Test func fontFamily_inter_mapsToSansSerif() {
        #expect(prefs(typography: TypographySettings(fontFamily: .inter)).fontFamily == .sansSerif)
    }

    // MARK: - publisherStyles + scroll + pageMargins

    @Test func publisherStyles_isFalse_soOverridesApply() {
        // Must be false or Readium ignores our font/theme overrides.
        #expect(prefs().publisherStyles == false)
    }

    /// Task 0001: EPUB is paged-only — the mapping never enables scroll.
    @Test func scroll_isAlwaysFalse() {
        #expect(prefs().scroll == false)
        #expect(prefs(theme: .dark).scroll == false)
    }

    @Test func pageMargins_givesTwentyFourPointPhoneGutter() throws {
        let m = try #require(prefs().pageMargins)
        #expect(m.isFinite)
        #expect(m == 1.2)
        #expect(m == ReadiumEPUBReaderViewModel.defaultPageMargins)
    }

    @Test func justifiedTypographyCSS_setsHyphenationLimits() {
        let css = ReadiumReaderCoordinator.justifiedTypographyCSS
        #expect(!css.contains("--USER__paraIndent"))
        #expect(css.contains("letter-spacing:var(--USER__letterSpacing) !important;"))
        #expect(css.contains("-webkit-hyphenate-limit-before:3;"))
        #expect(css.contains("-webkit-hyphenate-limit-after:3;"))
        #expect(css.contains("-webkit-hyphenate-limit-lines:2;"))
        #expect(css.contains("hyphenate-limit-chars:6 3 3;"))
        #expect(css.contains("h1,h2,h3,h4,h5,h6,pre,code"))
        #expect(css.contains("word-spacing:normal !important;"))
        #expect(ReadiumReaderCoordinator.justifiedTypographyStyleJS.contains(
            ReadiumReaderCoordinator.justifiedTypographyStyleID
        ))
    }

    // MARK: - Bundled Readium font-family declarations (Task 0004)

    @Test func bundledFontFamilyDeclarations_registersLiterataAllFourWeights() throws {
        let declarations = ReadiumEPUBReaderViewModel.bundledFontFamilyDeclarations()
        let literata = try #require(
            declarations.first(where: { $0.fontFamily == .literata }),
            "Expected Literata CSSFontFamilyDeclaration to be registered"
        )
        #expect(literata.alternates == [.serif])

        let html = "<html><head></head><body><p>Hello</p></body></html>"
        var servedNames: [String] = []
        let injected = try literata.inject(in: html) { fileURL in
            let name = fileURL.lastPathSegment ?? "unknown"
            servedNames.append(name)
            return HTTPURL(string: "http://localhost/assets/fonts/\(name)")!
        }

        #expect(Set(servedNames) == [
            "Literata-Regular.ttf",
            "Literata-Italic.ttf",
            "Literata-Bold.ttf",
            "Literata-BoldItalic.ttf",
        ])
        #expect(injected.contains("font-family: \"Literata\""))
        #expect(injected.contains("font-style: normal"))
        #expect(injected.contains("font-style: italic"))
        #expect(injected.contains("font-weight: 400"))
        #expect(injected.contains("font-weight: 700"))
    }

    // MARK: - Determinism

    @Test func mapping_isDeterministic_sameInputsEqualOutput() {
        let typo = TypographySettings(fontSize: 24, lineSpacing: 1.6, fontFamily: .serif)
        let a = ReadiumEPUBReaderViewModel.epubPreferences(theme: .sepia, typography: typo, calibratedFontSizePt: 24)
        let b = ReadiumEPUBReaderViewModel.epubPreferences(theme: .sepia, typography: typo, calibratedFontSizePt: 24)
        #expect(a.theme == b.theme)
        #expect(a.backgroundColor == b.backgroundColor)
        #expect(a.textColor == b.textColor)
        #expect(a.fontSize == b.fontSize)
        #expect(a.lineHeight == b.lineHeight)
        #expect(a.fontFamily == b.fontFamily)
        #expect(a.scroll == b.scroll)
        #expect(a.publisherStyles == b.publisherStyles)
        #expect(a.pageMargins == b.pageMargins)
    }

    // MARK: - WI-5 default-preferences wrapper (paged)

    @Test func defaultWrapper_isPaged() {
        #expect(ReadiumEPUBReaderViewModel.epubPreferences().scroll == false)
    }

    // MARK: - WI-7 photo/custom-background compositing (transparent navigator)

    /// When a custom decorative background should show through, the navigator's
    /// HTML body must NOT paint an opaque color — the mapping returns a NIL
    /// `backgroundColor`. Readium injects the `--USER__backgroundColor` body rule
    /// only when this is non-nil, so nil leaves the body transparent over the
    /// already-`.clear` spine WebViews and the composited `ThemeBackgroundView`
    /// behind shows through. The text color stays the legible theme ink.
    /// (Readium's `Color` is RGB-only with no alpha — nil is the only lever.)
    @Test func transparentBackground_clearsBackgroundColor_keepsTextColor() {
        let p = ReadiumEPUBReaderViewModel.epubPreferences(
            theme: .photo, typography: TypographySettings(),
            calibratedFontSizePt: 18, transparentBackground: true
        )
        #expect(p.backgroundColor == nil)
        // Text color must stay the theme ink for legibility over the image.
        #expect(p.textColor == Color(uiColor: ReaderThemeV2.photo.inkColor))
        // The natural theme→base collapse is preserved (`.photo → .dark`); the
        // opaque `:root` background the night appearance would inject is cleared
        // by the coordinator's `setupUserScripts` injection, not a base swap.
        #expect(p.theme?.rawValue == "dark")
    }

    /// Default (no transparency) is unchanged — the opaque theme color path that
    /// every existing test pins must keep rendering the solid theme background.
    @Test func transparentBackground_defaultsFalse_keepsOpaqueThemeColor() {
        let p = ReadiumEPUBReaderViewModel.epubPreferences(
            theme: .photo, typography: TypographySettings(),
            calibratedFontSizePt: 18
        )
        #expect(p.backgroundColor == Color(uiColor: ReaderThemeV2.photo.backgroundColor))
    }

    /// The pure decision: transparency is requested only when a custom background
    /// is enabled AND an image actually exists for the theme. Either missing →
    /// opaque (no regression for normal themes / enabled-but-no-image).
    @Test(arguments: [
        (true, true, true),
        (true, false, false),
        (false, true, false),
        (false, false, false),
    ])
    func shouldRenderTransparent_requiresBothEnabledAndImage(
        _ useCustomBackground: Bool, _ hasImage: Bool, _ expected: Bool
    ) {
        #expect(
            ReadiumEPUBReaderViewModel.shouldRenderTransparentBackground(
                useCustomBackground: useCustomBackground, hasBackgroundImage: hasImage
            ) == expected
        )
    }
}
