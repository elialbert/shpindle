// Purpose: Feature #42 Phase 1 WI-6 — the pure, nonisolated Readium `Locator` ↔
// `ShpindleLocator` envelope mapping pair for the Readium EPUB reader. Extracted
// from `ReadiumEPUBReaderViewModel.swift` to keep that file focused on the open
// lifecycle + debounced save/restore wiring; the mapping is a side-effect-free
// translation that unit-tests without a render.
//
// Key decisions:
// - Authoritative leg is `readiumLocatorJSON` — Readium's own deterministic
//   `jsonString()` (sorted keys, preserves href/type/locations). Decode back via
//   the symmetric `Locator(jsonString:)`.
// - The legacy `Locator` leg is intentionally lossy (href + progression only):
//   it exists so readers of `loadPosition` (backup, sync, mode handoff) can
//   resume at an approximate position. Full fidelity lives in the Readium leg.
// - `try?` everywhere — a serialization/decode failure degrades to nil, never
//   throws (the SwiftData-safe posture documented on `ShpindleLocator`).
//
// WI-7 (preferences): adds the FULL `EPUBPreferences` mapping that translates
// Shpindle's existing reader settings — `ReaderThemeV2` + `TypographySettings`
// — into the preferences the Readium navigator applies live (always paged,
// task 0001). Key decisions:
// - Theme: Shpindle's 4 themes collapse onto Readium's 3 bases (`paper → .light`,
//   `sepia → .sepia`, `dark`/`oled`/`photo → .dark`) AND each carries Shpindle's
//   theme background and EPUB-specific body ink as explicit `Color` overrides.
//   `EPUBSettings.effectiveBackgroundColor` is `backgroundColor ?? theme.bg`, so
//   the explicit color WINS over the base swatch — the base theme only seeds the
//   CSS class (selection/link tinting, image filter) while Shpindle's warm paper /
//   pure-black oled / photo overlay render faithfully. (`Color(uiColor:)` drops
//   alpha; bg/ink tokens are all alpha 1.0 so no loss.)
// - fontSize: Readium's `fontSize` is a MULTIPLIER (1.0 = 100% of the publisher
//   base), not an absolute pt. Shpindle's `TypographySettings.fontSize` default is
//   18pt, so we map `pt / 18 → multiplier` (18 → 1.0, 36 → 2.0, 12 → 0.66, 64 →
//   3.55). This is independent of the legacy engine's calibrated-px CSS injection
//   (a different model); a Phase-1 approximation refined by device verification.
// - lineHeight = `lineSpacing` (both are multipliers in compatible ranges).
// - fontFamily: `.system → nil` (publisher default), `.serif → .serif`,
//   `.monospace → .monospace`. Bundled custom faces map to the closest Readium
//   generic (`.sourceSerif4 → .serif`, `.inter → .sansSerif`) — registering the
//   .otf with the navigator's `fontFamilyDeclarations` (a file-serving
//   `CSSFontFamilyDeclaration`) is a documented Phase-1 follow-up.
// - publisherStyles = false so Shpindle's font/theme overrides actually apply over
//   the book's own CSS (Readium ignores most overrides when publisherStyles on).
// - pageMargins = 1.2 times the Readium gutter. The host handles vertical insets.
//
// WI-7 photo/custom-background compositing (resolves the prior Phase-1
// limitation that gated the WI-14 default-ON flip): the `.photo` theme +
// `useCustomBackground` with a stored image now composites the decorative
// background behind the rendered text, matching the legacy EPUB engine's
// `ThemeBackgroundView`. `ReadiumEPUBHost` layers `ThemeBackgroundView` in a
// `ZStack` behind the navigator, and when `shouldRenderTransparentBackground`
// is true the host passes `transparentBackground: true` here (CLEAR HTML body
// background) AND the representable sets the navigator view + its internal
// spine `WKWebView`s transparent (`isOpaque = false` / `.clear`), so the
// composited image/color shows through. The text color stays the theme ink for
// legibility. Normal themes (no custom background, or enabled-but-no-image)
// keep the unchanged opaque theme-color path — no regression.
//
// @coordinates-with ReadiumEPUBReaderViewModel.swift, ShpindleLocator.swift,
//   Locator.swift, ReaderThemeV2.swift, TypographySettings.swift

import Foundation
import ReadiumShared
import ReadiumNavigator

extension ReadiumNavigator.FontFamily {
    /// Bundled Literata serif reading typeface (SIL OFL 1.1, Task 0004).
    /// Registered via `EPUBNavigatorViewController.Configuration.fontFamilyDeclarations`.
    nonisolated static var literata: FontFamily { FontFamily(rawValue: "Literata") }
}

extension ReadiumEPUBReaderViewModel {

    // MARK: - Full preferences mapping (WI-7)

    /// The font-size pt that anchors the Readium multiplier at 1.0 (= 100% of
    /// the publisher base). Shpindle's unified `TypographySettings.fontSize`
    /// default is 18pt, so a CALIBRATED `.epub` size equal to this base maps to
    /// 1.0. (Gate-4 round-1: the multiplier is computed from the calibrated
    /// `.epub` size, not the raw unified pt — see `epubPreferences`.)
    nonisolated static var fontSizeBasePt: CGFloat { 18.0 }

    /// Horizontal page-margin factor. Phone portrait uses 24pt per side (20pt × 1.2).
    nonisolated static var defaultPageMargins: Double { 1.2 }

    nonisolated static var hyphenateLimitWordLength: Int { 6 }
    nonisolated static var hyphenateLimitBefore: Int { 3 }
    nonisolated static var hyphenateLimitAfter: Int { 3 }
    nonisolated static var hyphenateLimitLines: Int { 2 }

    /// Translates Shpindle's reader settings into a full Readium `EPUBPreferences`
    /// the navigator applies live. Pure + `nonisolated static` so the mapping is
    /// unit-testable without a render. See the file header for every decision.
    ///
    /// `calibratedFontSizePt` is the per-format-calibrated EPUB point size the
    /// host computes via `ReaderSettingsStore.calibrator.calibratedSize(
    /// forUnified: typography.fontSize, target: .epub)` (Gate-4 round-1 Medium):
    /// the legacy EPUB engine renders through that same `.epub` calibration band,
    /// so feeding the calibrated value (not the raw unified pt) keeps perceived
    /// size consistent across the legacy and Readium engines. The Readium
    /// `fontSize` is a MULTIPLIER of the publisher base, so we divide by
    /// `fontSizeBasePt`.
    ///
    /// `transparentBackground` (WI-7 refinement): when a custom decorative
    /// background should show THROUGH the rendered text (the `.photo` / custom
    /// path with an image stored for the theme), `backgroundColor` is set to NIL.
    /// Readium's `ReadiumCSS` injects the `--USER__backgroundColor` HTML body
    /// rule ONLY when `backgroundColor` is non-nil (see `ReadiumCSS.swift`), so a
    /// nil leaves the body transparent over the already-`.clear` spine WebViews —
    /// the SwiftUI `ThemeBackgroundView` composed behind the navigator then shows
    /// through. (Readium's `Color` is RGB-only with no alpha, so an explicit
    /// "clear" color is impossible — nil is the correct lever.) Paired with the
    /// representable forcing the navigator container view `.clear` (Readium
    /// otherwise paints it `effectiveBackgroundColor` = the theme swatch when the
    /// pref is nil). The text color stays the theme ink for legibility over the
    /// image. Default `false` → the unchanged opaque theme-color path.
    nonisolated static func epubPreferences(
        theme: ReaderThemeV2,
        typography: TypographySettings,
        calibratedFontSizePt: CGFloat,
        transparentBackground: Bool = false,
        isCJKContent: Bool = false,
        screenBrightness: Double = 1,
        textBrightnessOffset: Double = 0
    ) -> EPUBPreferences {
        let bg: ReadiumNavigator.Color? = transparentBackground
            ? nil
            : Color(uiColor: theme.backgroundColor)
        // The natural theme→base collapse is kept even when transparent: the
        // OPAQUE `:root { background: --RS__backgroundColor !important }` that the
        // night/sepia appearances inject (and which occludes the composited
        // `ThemeBackgroundView` even when `body` is clear — device-verified) is
        // overridden by the coordinator's `setupUserScripts` transparent-`:root`
        // injection, not by swapping the base. This preserves the appearance's
        // selection/link tinting + image handling and the explicit theme ink.
        return EPUBPreferences(
            backgroundColor: bg,
            fontFamily: readiumFontFamily(for: typography.fontFamily),
            fontSize: Double(calibratedFontSizePt / fontSizeBasePt),
            // Bug #336: enable hyphenation explicitly. Feature #95 assumed
            // Readium auto-enables hyphenation when justify is on, but justified
            // Latin still stretched inter-word spaces ("body's␣␣␣␣chemistry").
            // Setting `hyphens: true` makes ReadiumCSS break long lines at
            // hyphenation points instead of gapping. CJK is unaffected (it
            // doesn't hyphenate; justify stays clean). Declared before
            // `lineHeight` per the `EPUBPreferences` init parameter order.
            hyphens: true,
            // Readium halves this value when converting to rem.
            letterSpacing: isCJKContent && typography.cjkSpacing ? 0.1 : nil,
            lineHeight: Double(typography.lineSpacing),
            pageMargins: defaultPageMargins,
            // Task 0251: nil, so the book's own indents, gaps and section breaks
            // show. Readium's overrides are `!important` on every `p`.
            paragraphIndent: nil,
            paragraphSpacing: nil,
            publisherStyles: false,
            // Task 0001: EPUB is paged-only. If scrolling returns it will be
            // this Readium preference, not the removed custom WebView engine.
            scroll: false,
            // Task 0004: Kindle-like defaults justify body text paired with
            // `hyphens: true` above so Latin lines break cleanly at hyphenation
            // points. Headings stay un-justified via the coordinator's heading
            // alignment user script.
            textAlign: .justify,
            textColor: Color(uiColor: theme.epubTextColor(
                screenBrightness: screenBrightness, offset: textBrightnessOffset
            )),
            theme: readiumTheme(for: theme),
            wordSpacing: isCJKContent ? nil : 0
        )
    }

    /// Bug #336: is `tag` (a BCP-47-ish `dc:language` value) a CJK language?
    /// Drives spacing preferences. Matches on the
    /// primary subtag so `zh`, `zh-Hans`, `ja-JP`, `ko` all qualify.
    nonisolated static func isCJKLanguage(_ tag: String?) -> Bool {
        guard let tag, !tag.isEmpty else { return false }
        let primary = tag.lowercased()
            .split(separator: "-").first.map(String.init) ?? tag.lowercased()
        return ["zh", "ja", "ko"].contains(primary)
    }

    /// Pure decision: should the Readium navigator render with a transparent
    /// background so the composed `ThemeBackgroundView` (decorative image + color)
    /// shows through? True only when a custom background is enabled AND an image
    /// actually exists for the theme — otherwise the opaque theme-color path is
    /// unchanged (no regression for normal themes or enabled-but-no-image).
    nonisolated static func shouldRenderTransparentBackground(
        useCustomBackground: Bool,
        hasBackgroundImage: Bool
    ) -> Bool {
        useCustomBackground && hasBackgroundImage
    }

    /// Collapses Shpindle's 4 themes onto Readium's 3 base themes. The base seeds
    /// the CSS class; the explicit bg/ink colors (set alongside) carry the exact
    /// Shpindle shade and win via `effectiveBackgroundColor`.
    nonisolated static func readiumTheme(for theme: ReaderThemeV2) -> ReadiumNavigator.Theme {
        switch theme {
        case .paper: return .light
        case .sepia: return .sepia
        case .dark, .photo: return .dark
        }
    }

    /// Maps Shpindle's `ReaderFontFamily` to a Readium `FontFamily`.
    ///
    /// Gate-4 round-1 Medium: `.system` maps to `.sansSerif`, NOT nil. Because
    /// these preferences set `publisherStyles = false`, a nil `fontFamily` makes
    /// Readium fall back to its OWN base stack (an old-style serif), not the
    /// platform/system sans-serif Shpindle's `.system` means everywhere else
    /// (`UIFont.systemFont` → San Francisco). `.sansSerif` is the closest Readium
    /// generic to SF (Readium has no SF face). Bundled custom faces map to the
    /// closest generic class — registering the .otf via the navigator's
    /// `fontFamilyDeclarations` (a file-serving `CSSFontFamilyDeclaration`) is a
    /// documented Phase-1 follow-up.
    nonisolated static func readiumFontFamily(
        for family: ReaderFontFamily
    ) -> ReadiumNavigator.FontFamily? {
        switch family {
        case .literata: return .literata
        case .system: return .sansSerif
        case .serif, .sourceSerif4: return .serif
        case .monospace: return .monospace
        case .inter: return .sansSerif
        }
    }

    /// Task 0004: registers bundled Literata static TTF weights (regular,
    /// italic, bold, bold-italic) with Readium so its internal `WebViewServer`
    /// serves the local files and injects `@font-face` rules into each EPUB
    /// spine document. Falls back to `.serif` for glyphs outside Literata
    /// (e.g., CJK). Pure over `bundle` for unit testing.
    nonisolated static func bundledFontFamilyDeclarations(
        bundle: Bundle = .main
    ) -> [AnyHTMLFontFamilyDeclaration] {
        let faceSpecs: [(resource: String, style: CSSFontStyle, weight: CSSStandardFontWeight)] = [
            ("Literata-Regular", .normal, .normal),
            ("Literata-Italic", .italic, .normal),
            ("Literata-Bold", .normal, .bold),
            ("Literata-BoldItalic", .italic, .bold),
        ]
        let faces: [CSSFontFace] = faceSpecs.compactMap { spec in
            guard let url = bundle.url(forResource: spec.resource, withExtension: "ttf"),
                  let fileURL = FileURL(url: url) else {
                return nil
            }
            return CSSFontFace(
                file: fileURL,
                style: spec.style,
                weight: .standard(spec.weight)
            )
        }
        guard !faces.isEmpty else { return [] }
        return [
            CSSFontFamilyDeclaration(
                fontFamily: .literata,
                alternates: [.serif],
                fontFaces: faces
            ).eraseToAnyHTMLFontFamilyDeclaration()
        ]
    }

    /// Wraps a Readium `Locator` in a durable `ShpindleLocator` envelope tagged
    /// `engine: .readium`. The authoritative leg is `readiumLocatorJSON` —
    /// Readium's own deterministic `jsonString()` serialization (sorted keys,
    /// preserves `href`/`type`/`locations`). A best-effort, intentionally lossy
    /// legacy `Locator` (just `href` + `progression`) is also carried so a
    /// `loadPosition` reader can resume at an approximate position. Returns nil only
    /// if Readium fails to serialize the locator (it never should — logged by
    /// the caller).
    nonisolated static func makeShpindleLocator(
        from readiumLocator: ReadiumShared.Locator,
        fingerprintKey: String,
        fingerprint: DocumentFingerprint,
        originalFormat: BookFormat
    ) -> ShpindleLocator? {
        guard let json = try? readiumLocator.jsonString() else { return nil }
        // #109 WI-2: Readium can hand back a non-finite progression on some
        // resources — repair the legacy fallback so the persisted envelope's
        // lossy leg is always a valid locator.
        let legacy = Locator(
            bookFingerprint: fingerprint,
            href: readiumLocator.href.string,
            progression: readiumLocator.locations.progression,
            totalProgression: readiumLocator.locations.totalProgression,
            cfi: nil, page: nil,
            charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil
        ).repairedForCanonicalization()
        return ShpindleLocator(
            fingerprintKey: fingerprintKey,
            originalFormat: originalFormat,
            engine: .readium,
            readiumLocatorJSON: json,
            legacyLocator: legacy
        )
    }

    /// Task 0173: `a` and `b` are the same place in the text: the same chapter
    /// and the same valid content anchor, whatever progression their layouts
    /// gave. False when either has no anchor.
    nonisolated static func isSamePlace(_ a: ReadiumShared.Locator, _ b: ReadiumShared.Locator) -> Bool {
        guard let x = ContentAnchor(locator: a), let y = ContentAnchor(locator: b) else { return false }
        return x == y && a.href.isEquivalentTo(b.href)
    }

    /// Task 0173: `locator` with the content anchor of the server locator JSON
    /// `data`, when both name the same chapter. Untrusted: bounded by
    /// `ContentAnchor` and by the sync locator size limit.
    nonisolated static func attachingContentAnchor(
        from data: Data, to locator: ReadiumShared.Locator, readingOrder: [String]
    ) -> ReadiumShared.Locator {
        guard data.count <= ShpindexPositionLocator.maxLocatorBytes,
              let server = try? ReadiumShared.Locator(jsonString: String(decoding: data, as: UTF8.self)),
              let anchor = ContentAnchor(locator: server),
              let serverHref = ReadiumDecorationHighlightAdapter.resolveHref(server.href.string, against: readingOrder),
              let href = ReadiumDecorationHighlightAdapter.resolveHref(locator.href.string, against: readingOrder),
              serverHref == href
        else { return locator }
        return anchor.attached(to: locator)
    }

    /// Decodes the Readium `Locator` back out of a `.readium` envelope. Returns
    /// nil for a non-Readium envelope, a nil/malformed `readiumLocatorJSON`, or
    /// any decode failure — `try?`, never throws (SwiftData-safe posture).
    nonisolated static func readiumLocator(
        from envelope: ShpindleLocator
    ) -> ReadiumShared.Locator? {
        guard envelope.engine == .readium, let json = envelope.readiumLocatorJSON else {
            return nil
        }
        return try? ReadiumShared.Locator(jsonString: json)
    }
}
