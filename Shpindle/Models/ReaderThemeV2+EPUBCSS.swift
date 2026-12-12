// Purpose: Feature #60 WI-4 — EPUB CSS injection driven by the V2
// token surface. Emits the `<style id="shpindle-theme">` blob that
// `EPUBReaderContainerView` threads into `EPUBWebViewBridge`.
//
// The style-element id deliberately matches the legacy injection
// path's id (`shpindle-theme`) because `EPUBWebViewBridgeJS.
// injectThemeCSSJS` strips the wrapper and re-injects under a fixed
// id — there is no runtime caller that needs to distinguish V2 from
// legacy CSS, so introducing a second id would only confuse future
// readers without buying anything.
//
// Replaces the legacy `ReaderTheme.epubOverrideCSS` call path for new
// EPUB renders. The legacy helper is left in place for tests and any
// surface still on the 3-theme enum until WI-5+ migrates them.
//
// Token mapping (per design bundle `dev-docs/designs/shpindle-fidelity-v1/
// project/shpindle-themes.jsx`):
//   - `html { background-color: bg }` — outer page-frame tint.
//   - `body { background-color: paper }` — text-container surface,
//     gives the paper-stack effect distinct from the outer frame.
//     Photo theme's paper is alpha-blended so the photo shows through.
//   - `color: ink` — primary text.
//   - `a:link { color: accent }` — single restrained accent across
//     chrome and links per the three-stop oxblood family.
//   - `a:visited { color: sub }` — secondary token.
//   - `hr, td, th { border: rule }` — hairline dividers, alpha-blended
//     over ink so they render correctly across paper tints.
//
// Photo theme: when a `backgroundImageURL` is passed in, also emits
// `html { background-image: url(...) }` plus cover/fixed sizing so the
// photo fills the viewport and stays fixed across scroll. Without a
// URL, falls back to the flat outer bg + alpha-blended paper overlay
// so the theme is still legible.
//
// @coordinates-with: ReaderThemeV2.swift (token surface),
//   ReaderTypography.swift (WI-1 font registry — single source for
//   the CSS font-family stack), EPUBReaderContainerView.swift (the
//   WI-4 call site that threads this CSS into the WKWebView).

import Foundation
#if canImport(UIKit)
import UIKit

extension ReaderThemeV2 {
    /// Generates the `<style id="shpindle-theme">` blob applied to
    /// EPUB content via `EPUBWebViewBridge`. The id deliberately
    /// matches the legacy injection path (see file header for why).
    ///
    /// - Parameters:
    ///   - fontSize: caller-passed CSS pixel size for body text.
    ///   - lineHeight: multiplier (1.6 by default; matches legacy).
    ///   - letterSpacing: em offset; 0 means `letter-spacing: normal`.
    ///   - fontFamily: drives the CSS font stack via
    ///     `ReaderTypography.cssFontStack(for:)` so the stack
    ///     definitions live in one place.
    ///   - backgroundImageURL: Photo theme only. When non-nil and
    ///     `usesBackgroundImage` is true, emits an additional
    ///     `html { background-image: url(...) }` rule. For all other
    ///     themes the URL is ignored; passing one does not change the
    ///     output. Non-Photo themes never emit a background-image rule.
    func epubOverrideCSS(
        fontSize: CGFloat,
        lineHeight: CGFloat = 1.6,
        letterSpacing: CGFloat = 0,
        fontFamily: ReaderFontFamily = .system,
        backgroundImageURL: URL? = nil
    ) -> String {
        let outerBG = Self.cssColor(self.backgroundColor)
        let paperBG = Self.cssColor(self.paperColor)
        let ink = Self.cssColor(self.inkColor)
        let sub = Self.cssColor(self.subColor)
        let rule = Self.cssColor(self.ruleColor)
        let accent = Self.cssColor(self.accentColor)

        let size = String(format: "%.1f", fontSize)
        let lh = String(format: "%.2f", lineHeight)
        let ls = letterSpacing > 0
            ? String(format: "%.2fem", letterSpacing)
            : "normal"
        let fontStack = ReaderTypography.cssFontStack(for: fontFamily)

        let imageRule = Self.backgroundImageRule(
            for: self, url: backgroundImageURL, outerBG: outerBG
        )

        // Feature #68 (+ bug #331): chapter-start drop-cap.
        // `:is(body, .shpindle-chapter-content) > p:first-of-type` (child
        // combinator under either parent) targets the first top-level <p>
        // of a chapter in BOTH the paged shape (body > p) and the #71
        // continuous-scroll stitch, where the chapter body is wrapped in
        // <div class="shpindle-chapter-content"> inside the spine <section>.
        // A section-wrapped first <p> inside the chapter's own markup is
        // safely missed (no wrong drop-cap). `accent` is the theme's oxblood
        // token, already computed above. The book's own <h1>..<h6> rule is
        // untouched — no Shpindle heading is injected (no duplicate).
        let dropCapRule = Self.dropCapCSSRule(accent: accent)

        // The style-id is "shpindle-theme" (not "-v2") because
        // `EPUBWebViewBridgeJS.injectThemeCSSJS` extracts the inner CSS
        // and reinserts it under the fixed id "shpindle-theme" so a
        // theme switch can locate-and-replace the previous element.
        // Emitting "-v2" here would be misleading documentation.
        return """
        <style id="shpindle-theme">\
        html { \
          background-color: \(outerBG) !important; \
        }\
        \(imageRule)\
        html, body { \
          color: \(ink) !important; \
          font-size: \(size)px !important; \
          font-family: \(fontStack) !important; \
          line-height: \(lh) !important; \
          letter-spacing: \(ls) !important; \
          -webkit-text-size-adjust: 100%; \
          text-rendering: optimizeLegibility; \
          word-break: break-word; \
          overflow-wrap: break-word; \
        }\
        body { \
          background-color: \(paperBG) !important; \
          padding: 2em 16px !important; \
          margin: 0 !important; \
        }\
        p, div, span, li, td, th, dd, dt, blockquote, figcaption, section, article, aside, main, header, footer, figure, font { \
          font-size: inherit !important; \
          line-height: inherit !important; \
          color: inherit !important; \
        }\
        h1,h2,h3,h4,h5,h6 { \
          font-size: revert !important; \
          line-height: 1.3 !important; \
          color: \(ink) !important; \
        }\
        p:not([style*="text-align"]):not([align]):not([class*="center"]):not([class*="right"]):is(:lang(zh), :lang(ja), :lang(ko)) { \
          text-align: justify !important; \
        }\
        p:not([style*="text-align"]):not([align]):not([class*="center"]):not([class*="right"]) { \
          -webkit-hyphens: auto; \
          hyphens: auto; \
        }\
        body * { \
          font-family: inherit !important; \
        }\
        pre, code, samp, kbd, pre *, code *, samp *, kbd * { \
          font-family: ui-monospace, 'SF Mono', Menlo, 'Courier New', monospace !important; \
          font-size: 0.85em !important; \
          line-height: 1.45 !important; \
          white-space: pre-wrap !important; \
          word-break: break-all !important; \
        }\
        a:link { color: \(accent) !important; text-decoration: underline; }\
        a:visited { color: \(sub) !important; text-decoration: underline; }\
        \(dropCapRule)\
        img, svg, video { \
          max-width: 100% !important; \
          height: auto !important; \
          object-fit: contain; \
        }\
        table { \
          max-width: 100% !important; \
          border-collapse: collapse; \
          font-size: 0.9em !important; \
          overflow-x: auto; \
          display: block; \
        }\
        td, th { \
          padding: 4px 8px; \
          border: 1px solid \(rule); \
        }\
        hr { \
          border: none; \
          border-top: 1px solid \(rule); \
          margin: 1em 0; \
        }\
        ::selection { \
          background-color: \(accent); \
          color: \(paperBG); \
        }\
        </style>
        """
    }

    // MARK: - Helpers

    /// Feature #68: builds the chapter-start drop-cap CSS rule appended
    /// to the EPUB override blob. The selector
    /// `:is(body, .shpindle-chapter-content) > p:first-of-type::first-letter`
    /// uses the child combinator under EITHER parent so it matches the first
    /// top-level `<p>` of a chapter in BOTH render shapes:
    /// - **paged / single-section** (legacy `loadFileURL`): `body > p` — the
    ///   chapter's own `<body>` holds the `<p>` directly.
    /// - **continuous-scroll stitch** (feature #71, bug #331): each chapter's
    ///   body is stitched as
    ///   `<section data-shpindle-spine-index="N"> … <div class="shpindle-chapter-content">{body}</div></section>`
    ///   (see `EPUBContinuousScrollJS.sectionHTML` +
    ///   `EPUBChapterCSSScoper.chapterContentSelector`), so the first `<p>` is a
    ///   child of `.shpindle-chapter-content`, not `<body>` —
    ///   `.shpindle-chapter-content > p` matches it, one drop-cap per chapter.
    ///   A `<p>` nested deeper inside the chapter's own markup is still safely
    ///   missed (no wrong drop-cap).
    /// Declarations mirror the design (`shpindle-reader.jsx:383-390`) and
    /// the `ChapterStartTypography` constants; `accent` is the theme's
    /// oxblood token.
    private static func dropCapCSSRule(accent: String) -> String {
        let serifStack = ReaderTypography.cssFontStack(for: .sourceSerif4)
        return """
        :is(body, .shpindle-chapter-content) > p:first-of-type::first-letter { \
          font-family: \(serifStack) !important; \
          font-size: \(ChapterStartTypography.dropCapCSSFontSizeEm) !important; \
          font-weight: 600 !important; \
          line-height: 0.85 !important; \
          float: left !important; \
          margin-right: 0.06em !important; \
          margin-top: 0.05em !important; \
          color: \(accent) !important; \
        }
        """
    }

    /// Photo-only: emits the `html { background-image: ... }` rule when
    /// the caller supplied a URL. Returns an empty string for all other
    /// theme/URL combinations so the parent CSS stays untouched.
    ///
    /// The URL is taken from `URL.absoluteString` (percent-encoded for
    /// file:// URLs) and then run through `cssEscapeURL` to neutralise
    /// the two characters that can still break out of the `url("…")`
    /// context: `\` and `"`. `outerBG` is kept as a fallback so a
    /// slow-loading or missing image still has a visible background.
    ///
    /// **Caller note**: `EPUBReaderContainerView` (feature #60 WI-12,
    /// GH #795) supplies a base64 `data:` URL from
    /// `ThemeBackgroundStore.backgroundImageDataURL`, not a `file://`
    /// URL. A `data:` URL carries the image bytes inline, so it needs no
    /// WKWebView `allowingReadAccessTo` grant — a `file://` URL into
    /// `ThemeBackgroundStore` (Application Support) would sit outside the
    /// EPUB extraction directory the bridge scopes access to, and
    /// WKWebView would refuse it. This rule is URL-shape agnostic: any
    /// non-nil URL on the Photo theme emits the background-image rule.
    private static func backgroundImageRule(
        for theme: ReaderThemeV2, url: URL?, outerBG: String
    ) -> String {
        guard theme.usesBackgroundImage, let url else { return "" }
        let safeURL = cssEscapeURL(url.absoluteString)
        return """
        html { \
          background-image: url("\(safeURL)") !important; \
          background-color: \(outerBG) !important; \
          background-size: cover !important; \
          background-position: center !important; \
          background-attachment: fixed !important; \
          background-repeat: no-repeat !important; \
        }
        """
    }

    /// Escapes the two characters that can break out of CSS
    /// `url("…")` quoting: backslash (`\`) and the double-quote (`"`).
    /// Other unsafe characters are typically already percent-encoded
    /// in `URL.absoluteString` for file:// URLs. Order matters:
    /// escape the backslash first so a subsequently-inserted `\"` is
    /// not itself escaped again.
    ///
    /// `internal` (not `private`) so unit tests in `ShpindleTests` can
    /// exercise the helper directly — a black-box test through the
    /// CSS string is fooled by URL's own percent-encoding pass.
    static func cssEscapeURL(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    // MARK: - Feature #93: theme colors as CSS strings (Foliate AZW3/MOBI parity)

    /// The theme's text-container surface as a CSS color string (`rgb(...)`),
    /// for the Foliate book iframe `body { background }`. Mirrors the color
    /// EPUB paints onto `body { background-color }` in `epubOverrideCSS`.
    var paperColorCSS: String { Self.cssColor(self.paperColor) }

    /// The theme's primary body-text color as a CSS color string. Mirrors
    /// EPUB's `color: ink`.
    var inkColorCSS: String { Self.cssColor(self.inkColor) }

    /// Bug #340: the bare `::selection` rule (no `<style>` wrapper) for
    /// renderers that assemble their own stylesheet (Foliate `setStyles`).
    /// Same colors as the legacy engine's themeCSS rule.
    func selectionCSSRule() -> String {
        let colors = selectionCSSColors
        return "::selection{background-color:\(colors.accent) !important;color:\(colors.text) !important;}"
    }

    /// Bug #340: the selection-wash colors as CSS strings — the same
    /// `(accent, paper)` pair the legacy engine's `::selection` rule uses
    /// (`themeCSS` above), exposed so the Readium engine can inject an
    /// identical rule through its own channel.
    var selectionCSSColors: (accent: String, text: String) {
        (Self.cssColor(accentColor), Self.cssColor(paperColor))
    }

    /// Task 0168: the accent that paints the selection wash and the UIKit handles,
    /// dimmed with the screen in low light (Dark only; other themes and full
    /// brightness return `accentColor` unchanged). Display only.
    func selectionAccentColor(screenBrightness: Double) -> UIColor {
        let factor = LowLight.factor(isActive: supportsLowLight, screenBrightness: screenBrightness)
        guard factor < 1 else { return accentColor }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard accentColor.getRed(&r, green: &g, blue: &b, alpha: &a) else { return accentColor }
        let dim = LowLight.dimmed((Double(r), Double(g), Double(b)), factor: factor)
        return UIColor(red: dim.red, green: dim.green, blue: dim.blue, alpha: a)
    }

    /// `selectionCSSColors` with the accent dimmed as above.
    func selectionCSSColors(screenBrightness: Double) -> (accent: String, text: String) {
        (Self.cssColor(selectionAccentColor(screenBrightness: screenBrightness)), Self.cssColor(paperColor))
    }

    /// Renders a UIColor as a CSS `rgb(...)` or `rgba(...)` string,
    /// preserving the alpha channel that the design tokens encode on
    /// `paperColor` / `subColor` / `ruleColor`. Opaque colors emit
    /// `rgb(...)` for parity with legacy `ReaderTheme.cssColor` so
    /// existing CSS-substring assertions in other tests don't break.
    private static func cssColor(_ color: UIColor) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        let R = Int((r * 255).rounded())
        let G = Int((g * 255).rounded())
        let B = Int((b * 255).rounded())
        if a >= 0.999 {
            return "rgb(\(R),\(G),\(B))"
        }
        return String(format: "rgba(%d,%d,%d,%.2f)", R, G, B, Double(a))
    }
}

#endif
