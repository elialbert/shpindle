// Purpose: Typography settings model with font size, line spacing, font family, CJK spacing.
// Provides clamped setters to enforce valid ranges and Codable for @AppStorage persistence.
//
// Key decisions:
// - Font size range 12...64 (readable on phone to tablet; upper bound
//   raised from 32 to 64 per bug #166 partial fix to give EPUB users
//   headroom against book-stylesheet base-size compounding).
// - Line spacing multiplier 1.0...2.0 (tight to very loose).
// - Font family uses system fonts only (no custom font files).
// - CJK spacing flag adds inter-character spacing for CJK text.
// - Stored properties use private backing with clamped public setters.
//
// @coordinates-with: ReaderTheme.swift, ReaderSettingsStore.swift

import Foundation

/// Font family options for the reader.
///
/// Historical (preserved verbatim for per-book persistence compat):
///   - `.system` — platform default (`.systemFont`)
///   - `.serif` — Georgia
///   - `.monospace` — Menlo
///
/// Feature #60 WI-1 + Task 0004 additions (extension; existing cases are
/// unchanged and existing persisted rawValues continue to decode):
///   - `.literata` — bundled Google Play Books serif body face (SIL OFL 1.1),
///     default EPUB reading font
///   - `.sourceSerif4` — bundled body face for the visual identity
///   - `.inter` — bundled chrome face for the visual identity
enum ReaderFontFamily: String, Codable, CaseIterable, Sendable {
    case literata
    case system
    case serif
    case monospace
    case sourceSerif4
    case inter
}

/// Typography settings for reader display.
struct TypographySettings: Codable, Sendable, Equatable {

    // MARK: - Valid Ranges

    /// Allowed font size range (points).
    ///
    /// Bug #166 (partial fix): the upper bound was 32pt, which users
    /// reported as too small on EPUB — CSS `font-size` injection in
    /// `EPUBReaderContainerView` compounds with the book's own stylesheet
    /// base sizes, so 32pt often still renders smaller than the user
    /// wants. Raised to 64pt so users have headroom to dial in a
    /// comfortable size on EPUB without app-side per-renderer perceptual
    /// calibration. The cross-format-consistency half of bug #166
    /// (same numeric value rendering at different perceived sizes across
    /// TXT/EPUB/PDF/AZW3/MD) remains feature-class scope and is NOT
    /// addressed by this raise.
    static let fontSizeRange: ClosedRange<CGFloat> = 12...64

    /// Default reading body font size (points).
    ///
    /// Task 0020 (owner-may-flip readability default): bumped one step (+6.25%,
    /// 16 → 17pt) to bring Literata's x-height closer to Kindle Bookerly at the
    /// default size. Single source for init default + Codable fallback;
    /// existing users' persisted `fontSize` still wins on decode.
    static let defaultFontSize: CGFloat = 17

    /// Discrete font-size stops offered by the Display panel slider (Task 0020,
    /// owner-may-flip). 10 stops from 14pt to 32pt: ~6% steps around the 17pt
    /// default, progressive steps at larger sizes, and a lower ceiling than the
    /// storage range's 64pt so dragging snaps cleanly without jitter.
    static let fontSizeStops: [CGFloat] = [14, 15, 16, 17, 18, 20, 22, 25, 28, 32]

    /// Allowed line spacing multiplier range.
    static let lineSpacingRange: ClosedRange<CGFloat> = 1.0...2.0

    /// Discrete line-spacing stops offered by the Display panel slider (Task 0075).
    /// Evenly spaced 0.1× steps across `lineSpacingRange`; includes the default.
    /// Literal values (not computed) so each stop is the exact stored CGFloat.
    static let lineSpacingStops: [CGFloat] = [1.0, 1.1, 1.2, 1.3, 1.4, 1.5, 1.6, 1.7, 1.8, 1.9, 2.0]

    /// Nearest line-spacing stop to `value` (Task 0075). Used to display a
    /// legacy/off-stop stored value on the stepped slider. Non-finite input
    /// falls back to the default; ties resolve to the lower stop.
    static func nearestLineSpacingStop(to value: CGFloat) -> CGFloat {
        guard value.isFinite else { return defaultLineSpacing }
        var best = lineSpacingStops[0]
        for stop in lineSpacingStops where abs(stop - value) < abs(best - value) {
            best = stop
        }
        return best
    }

    /// VoiceOver value for a line-spacing stop, e.g. "1.5×".
    static func lineSpacingAccessibilityValue(_ value: CGFloat) -> String {
        "\(Double(value).formatted(.number.precision(.fractionLength(1))))×"
    }

    /// Default reading line spacing multiplier (Task 0004: Kindle-like 1.4–1.5
    /// leading, aligned to the 0.1 slider grid). Single source for init +
    /// Codable fallback.
    static let defaultLineSpacing: CGFloat = 1.5

    /// Default reading font family (Task 0004: bundled Literata). Single source
    /// for init + Codable fallback; previously persisted user choices win on
    /// decode.
    static let defaultFontFamily: ReaderFontFamily = .literata

    // MARK: - Properties

    /// Font size in points. Clamped to `fontSizeRange`.
    var fontSize: CGFloat {
        get { _fontSize }
        set { _fontSize = Self.clamp(newValue, to: Self.fontSizeRange) }
    }

    /// Line spacing multiplier. Clamped to `lineSpacingRange`.
    var lineSpacing: CGFloat {
        get { _lineSpacing }
        set { _lineSpacing = Self.clamp(newValue, to: Self.lineSpacingRange) }
    }

    /// Selected font family.
    var fontFamily: ReaderFontFamily

    /// Whether to apply CJK inter-character spacing.
    var cjkSpacing: Bool

    // MARK: - Private Backing

    private var _fontSize: CGFloat
    private var _lineSpacing: CGFloat

    // MARK: - Init

    init(
        fontSize: CGFloat = TypographySettings.defaultFontSize,
        lineSpacing: CGFloat = TypographySettings.defaultLineSpacing,
        fontFamily: ReaderFontFamily = TypographySettings.defaultFontFamily,
        cjkSpacing: Bool = false
    ) {
        self._fontSize = Self.clamp(fontSize, to: Self.fontSizeRange)
        self._lineSpacing = Self.clamp(lineSpacing, to: Self.lineSpacingRange)
        self.fontFamily = fontFamily
        self.cjkSpacing = cjkSpacing
    }

    // MARK: - Codable

    enum CodingKeys: String, CodingKey {
        case fontSize
        case lineSpacing
        case fontFamily
        case cjkSpacing
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawFontSize = (try? container.decodeIfPresent(CGFloat.self, forKey: .fontSize)) ?? Self.defaultFontSize
        let rawLineSpacing = (try? container.decodeIfPresent(CGFloat.self, forKey: .lineSpacing)) ?? Self.defaultLineSpacing
        self._fontSize = Self.clamp(rawFontSize, to: Self.fontSizeRange)
        self._lineSpacing = Self.clamp(rawLineSpacing, to: Self.lineSpacingRange)
        // Decode fontFamily with fallback to default for missing/unknown raw values
        if let rawFamily = try? container.decodeIfPresent(String.self, forKey: .fontFamily),
           let family = ReaderFontFamily(rawValue: rawFamily) {
            self.fontFamily = family
        } else {
            self.fontFamily = Self.defaultFontFamily
        }
        self.cjkSpacing = (try? container.decodeIfPresent(Bool.self, forKey: .cjkSpacing)) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(_fontSize, forKey: .fontSize)
        try container.encode(_lineSpacing, forKey: .lineSpacing)
        try container.encode(fontFamily, forKey: .fontFamily)
        try container.encode(cjkSpacing, forKey: .cjkSpacing)
    }

    // MARK: - Equatable

    static func == (lhs: TypographySettings, rhs: TypographySettings) -> Bool {
        lhs._fontSize == rhs._fontSize
            && lhs._lineSpacing == rhs._lineSpacing
            && lhs.fontFamily == rhs.fontFamily
            && lhs.cjkSpacing == rhs.cjkSpacing
    }

    // MARK: - Private

    private static func clamp(_ value: CGFloat, to range: ClosedRange<CGFloat>) -> CGFloat {
        min(max(value, range.lowerBound), range.upperBound)
    }
}
