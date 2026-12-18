import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
@Observable
@MainActor
final class ReaderSettingsStore {
    static let themeKey = "readerTheme"
    static let epubTextBrightnessOffsetKey = "readerEPUBTextBrightnessOffset"
    static let typographyKey = "readerTypography"
    static let useCustomBackgroundKey = "readerUseCustomBackground"
    static let defaultBackgroundOpacity = 0.15
    static let defaultEPUBTextBrightnessOffset = 0.0
    static let backgroundOpacityKey = "readerBackgroundOpacity"
    static let epubLayoutKey = "readerEPUBLayout"
    static let chineseConversionKey = "readerChineseConversion"
    static let showMarginPercentKey = "readerShowMarginPercent"
    static let showMarginClockKey = "readerShowMarginClock"
    static let hapticOnPageTurnKey = "readerHapticOnPageTurn"
    static let keepScreenAwakeKey = "readerKeepScreenAwake"
    static let showTimeLeftKey = "readerShowTimeLeft"

    /// Canonical list of every UserDefaults key this store persists. Single
    /// source of truth so consumers that need to clear/enumerate reader settings
    /// (e.g. the DebugBridge `reset` clean-slate — Bug #272) stay in sync as
    /// settings are added. A drift test (`ReaderSettingsStoreKeysTests`) asserts
    /// this matches the individual `*Key` constants.
    static let allPersistedDefaultsKeys: [String] = [
        themeKey, epubTextBrightnessOffsetKey, typographyKey, useCustomBackgroundKey,
        backgroundOpacityKey,
        epubLayoutKey,
        chineseConversionKey,
        showMarginPercentKey, showMarginClockKey,
        hapticOnPageTurnKey,
        keepScreenAwakeKey,
        showTimeLeftKey,
    ]

    /// The reader color theme. Feature #60 WI-11: migrated from the
    /// legacy 3-case `ReaderTheme` to the 5-case `ReaderThemeV2`
    /// (Paper / Sepia / Dark / Photo) so all 4 themes are
    /// user-selectable. Persisted as the V2 rawValue; legacy values
    /// (`light` / `sepia` / `dark`) still decode via
    /// `ReaderThemeV2(legacyOrNew:)`.
    var theme: ReaderThemeV2 {
        didSet { guard !suppressPersistence, !perBookOverrideActive else { return }; defaults.set(theme.rawValue, forKey: Self.themeKey) }
    }

    private var storedEPUBTextBrightnessOffset: Double

    /// Signed adjustment to automatic EPUB body ink. Zero selects the automatic value.
    var epubTextBrightnessOffset: Double {
        get { storedEPUBTextBrightnessOffset }
        set {
            storedEPUBTextBrightnessOffset = ReaderThemeV2.clampedEPUBTextBrightnessOffset(newValue)
            guard !suppressPersistence else { return }
            defaults.set(storedEPUBTextBrightnessOffset, forKey: Self.epubTextBrightnessOffsetKey)
        }
    }

    private static func loadEPUBTextBrightnessOffset(_ defaults: UserDefaults) -> Double {
        guard defaults.object(forKey: epubTextBrightnessOffsetKey) != nil else {
            return defaultEPUBTextBrightnessOffset
        }
        return ReaderThemeV2.clampedEPUBTextBrightnessOffset(defaults.double(forKey: epubTextBrightnessOffsetKey))
    }

    var epubLayout: EPUBLayoutPreference { didSet { guard !suppressPersistence else { return }; defaults.set(epubLayout.rawValue, forKey: Self.epubLayoutKey) } }
    /// Chinese Simplified/Traditional conversion direction (E04).
    var chineseConversion: ChineseConversionDirection {
        didSet { guard !suppressPersistence else { return }; defaults.set(chineseConversion.rawValue, forKey: Self.chineseConversionKey) }
    }
    /// Task 0007: full-screen margin readouts. Both default ON.
    var showMarginPercent: Bool {
        didSet { guard !suppressPersistence else { return }; defaults.set(showMarginPercent, forKey: Self.showMarginPercentKey) }
    }
    var showMarginClock: Bool {
        didSet { guard !suppressPersistence else { return }; defaults.set(showMarginClock, forKey: Self.showMarginClockKey) }
    }
    /// Task 0062: global, not per-book. Default OFF.
    var hapticOnPageTurn: Bool {
        didSet { guard !suppressPersistence else { return }; defaults.set(hapticOnPageTurn, forKey: Self.hapticOnPageTurnKey) }
    }
    /// Task 0108: global, device-local. "Time left in book" readout. Default OFF;
    /// while off nothing is computed.
    var showTimeLeft: Bool {
        didSet { guard !suppressPersistence else { return }; defaults.set(showTimeLeft, forKey: Self.showTimeLeftKey) }
    }
    /// Task 0094: global. Default 30 min.
    var keepScreenAwake: KeepAwakeSetting {
        didSet { guard !suppressPersistence else { return }; defaults.set(keepScreenAwake.rawValue, forKey: Self.keepScreenAwakeKey) }
    }
    var typography: TypographySettings {
        didSet {
            guard !suppressPersistence, !perBookOverrideActive else { return }
            if let data = try? JSONEncoder().encode(typography) { defaults.set(data, forKey: Self.typographyKey) }
        }
    }
    var useCustomBackground: Bool { didSet { guard !suppressPersistence else { return }; defaults.set(useCustomBackground, forKey: Self.useCustomBackgroundKey) } }
    var backgroundOpacity: Double {
        get { _backgroundOpacity }
        set { _backgroundOpacity = min(max(newValue, 0.0), 1.0); if !suppressPersistence { defaults.set(_backgroundOpacity, forKey: Self.backgroundOpacityKey) } }
    }
    private var _backgroundOpacity: Double
    /// Feature #60 WI-12 (#795): bumped by `ReaderSettingsPanel` whenever
    /// the custom background image is replaced on disk. Readers that cache
    /// the image — `EPUBReaderContainerView`'s injected `data:` URL,
    /// `ThemeBackgroundView`'s `UIImage` — observe this and re-read the
    /// file when the bytes change but `theme` / `useCustomBackground` do
    /// not. Session-scoped invalidation signal; never persisted.
    var customBackgroundRevision: Int = 0
    /// When true, property mutations do NOT write to UserDefaults (bug #84 audit fix).
    /// Used by `applyResolvedSettings` to avoid leaking per-book overrides into global defaults.
    private var suppressPersistence = false
    /// Task 0231: true while the open book has its own display settings
    /// ("Custom settings for this book"). Theme and typography edits then
    /// change this live store only (the panel saves them into the book's
    /// override file) and never the global defaults, which other books, the
    /// app colour scheme and the Shpindex prefs sync read. Every other
    /// setting stays global on purpose (text brightness and the custom
    /// background are device-local, layout/page turns/time left/margin
    /// readouts are app-wide reading preferences); the panel's per-book
    /// footer (`ReaderSettingsPanel.perBookFooter`) says so while the toggle
    /// is on. Set and cleared by `PerBookSettingsStore`'s
    /// `applyOnOpen` / `saveDisplaySnapshot` / `removeDisplayOverride`.
    var perBookOverrideActive = false
    private let defaults: UserDefaults

    /// Feature #70: maps the stored unified `typography.fontSize` to a
    /// per-renderer concrete value so the same slider number renders at a
    /// consistent perceived size across TXT/MD/EPUB/AZW3-MOBI. Stateless
    /// `Sendable` value type with the shipped `.standard` profile. Exposed
    /// `internal` (not `private`) so `EPUBReaderContainerView` (`.epub`
    /// target) can read it — the EPUB path builds its CSS inside its container
    /// view, not via this store's config accessors.
    let calibrator = FontSizeCalibrator()
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Task 0021: the page-turn setting is gone; drop any saved value.
        defaults.removeObject(forKey: "readerPageTurnAnimation")
        defaults.removeObject(forKey: "inkDrawToolbarAtTop")
        self.theme = Self.loadTheme(defaults)
        self.storedEPUBTextBrightnessOffset = Self.loadEPUBTextBrightnessOffset(defaults)
        self.typography = Self.loadTypography(defaults)
        self.epubLayout = Self.loadEPUBLayout(defaults)
        self.chineseConversion = Self.loadChineseConversion(defaults)
        self.showMarginPercent = defaults.object(forKey: Self.showMarginPercentKey) as? Bool ?? true
        self.showMarginClock = defaults.object(forKey: Self.showMarginClockKey) as? Bool ?? true
        self.hapticOnPageTurn = defaults.bool(forKey: Self.hapticOnPageTurnKey)
        self.showTimeLeft = defaults.bool(forKey: Self.showTimeLeftKey)
        self.keepScreenAwake = KeepAwakeSetting(rawValue: defaults.string(forKey: Self.keepScreenAwakeKey) ?? "") ?? .default
        self.useCustomBackground = defaults.bool(forKey: Self.useCustomBackgroundKey)
        self._backgroundOpacity = Self.loadBackgroundOpacity(defaults)
    }

    // MARK: - Loaders (single source of truth for init + reconcile)

    /// Feature #60 WI-11: decodes the persisted theme via
    /// `ReaderThemeV2(legacyOrNew:)` so a `readerTheme` value written by
    /// a pre-WI-11 build (legacy `ReaderTheme` rawValue) still resolves
    /// — `light` → `.paper`, `sepia` / `dark` unchanged. A missing or
    /// unknown value falls back to `.default` (`.dark`).
    private static func loadTheme(_ defaults: UserDefaults) -> ReaderThemeV2 {
        ReaderThemeV2(legacyOrNew: defaults.string(forKey: themeKey))
    }
    private static func loadTypography(_ defaults: UserDefaults) -> TypographySettings {
        if let data = defaults.data(forKey: typographyKey),
           let parsed = try? JSONDecoder().decode(TypographySettings.self, from: data) {
            return parsed
        }
        return TypographySettings()
    }
    private static func loadEPUBLayout(_ defaults: UserDefaults) -> EPUBLayoutPreference {
        EPUBLayoutPreference(rawValue: defaults.string(forKey: epubLayoutKey) ?? "") ?? .scroll
    }
    private static func loadChineseConversion(_ defaults: UserDefaults) -> ChineseConversionDirection {
        ChineseConversionDirection(rawValue: defaults.string(forKey: chineseConversionKey) ?? "") ?? .none
    }
    private static func loadBackgroundOpacity(_ defaults: UserDefaults) -> Double {
        min(max((defaults.object(forKey: backgroundOpacityKey) as? Double) ?? defaultBackgroundOpacity, 0.0), 1.0)
    }
    /// Bug #147: re-reads every key from UserDefaults and mirrors the
    /// values into this store. Used by `ReaderSettingsPanel` after
    /// disabling a per-book override — the override file is deleted but
    /// the live store still holds the per-book values until reopen.
    /// This method recomputes from the global defaults so the live
    /// reader reflects the new state immediately.
    /// Idempotent — when defaults already match, no writes happen.
    /// Suppresses persistence (defaults are the source of truth here;
    /// double-writing the same value is harmless but wasteful).
    func reconcileFromDefaults() {
        suppressPersistence = true
        defer { suppressPersistence = false }
        let newTextBrightness = Self.loadEPUBTextBrightnessOffset(defaults)
        if epubTextBrightnessOffset != newTextBrightness { epubTextBrightnessOffset = newTextBrightness }
        let newTheme = Self.loadTheme(defaults)
        if theme != newTheme { theme = newTheme }
        // Codex audit fix: load typography unconditionally (with default
        // fallback when defaults has no entry) — same shape as init.
        // The previous version only assigned when defaults had a
        // decodable value, leaving live per-book typography in place
        // for the common "global typography never customized" case.
        let newTypography = Self.loadTypography(defaults)
        if typography != newTypography { typography = newTypography }
        let newEPUBLayout = Self.loadEPUBLayout(defaults)
        if epubLayout != newEPUBLayout { epubLayout = newEPUBLayout }
        let newChinese = Self.loadChineseConversion(defaults)
        if chineseConversion != newChinese { chineseConversion = newChinese }
        let newUseCustomBg = defaults.bool(forKey: Self.useCustomBackgroundKey)
        if useCustomBackground != newUseCustomBg { useCustomBackground = newUseCustomBg }
        let newOpacity = Self.loadBackgroundOpacity(defaults)
        if backgroundOpacity != newOpacity { backgroundOpacity = newOpacity }
    }

    /// Applies resolved per-book settings onto this store instance (bug #84).
    /// Suppresses UserDefaults persistence so per-book overrides don't leak into global defaults.
    func applyResolvedSettings(_ resolved: ResolvedSettings) {
        suppressPersistence = true
        defer { suppressPersistence = false }
        // Feature #60 WI-11: decode the per-book `themeName` via the
        // strict `ReaderThemeV2(recognized:)` so a legacy value
        // (`light` → `.paper`) still applies, while an unknown / corrupt
        // value leaves the live theme untouched (no silent reset).
        if let t = ReaderThemeV2(recognized: resolved.themeName), t != theme { theme = t }
        if resolved.fontSize != typography.fontSize { typography.fontSize = resolved.fontSize }
        if resolved.lineSpacing != typography.lineSpacing { typography.lineSpacing = resolved.lineSpacing }
        if let f = ReaderFontFamily(rawValue: resolved.fontName), f != typography.fontFamily {
            typography.fontFamily = f
        }
        // Task 0231: the override stores CJK spacing as its letter spacing
        // (0 when off), so a per-book CJK toggle survives reopen.
        let cjkSpacing = resolved.letterSpacing > 0
        if cjkSpacing != typography.cjkSpacing { typography.cjkSpacing = cjkSpacing }
    }

    #if canImport(UIKit)
    /// Resolved UIFont for the reader body. Per Feature #60 WI-1, the
    /// 5-case `ReaderFontFamily` is handled uniformly by
    /// `ReaderTypography.body(for:size:)` which encodes the fallback
    /// chain for cases whose binary isn't bundled (`.sourceSerif4`
    /// falls back to Georgia; `.inter` falls back to the system font).
    var uiFont: UIFont {
        ReaderTypography.body(for: typography.fontFamily, size: typography.fontSize)
    }
    // Feature #60 WI-5/WI-11: reader colors come straight from
    // `ReaderThemeV2`'s token surface. WI-11 migrated `theme` itself to
    // `ReaderThemeV2`, so these accessors read its 5-token surface
    // (`backgroundColor` / `inkColor` / `subColor`) directly — no
    // `asV2` projection needed.
    var uiBackgroundColor: UIColor { theme.backgroundColor }
    var uiTextColor: UIColor { theme.inkColor }
    var uiSecondaryTextColor: UIColor { theme.subColor }
    /// Leading (point) for the *unified* font size — the anchor / preview
    /// metric. `ReaderSettingsPanel`'s live-preview `Text` reads this
    /// unchanged (feature #70 keeps the public signature stable).
    var lineSpacingPoints: CGFloat { Self.spacingPoints(fontSize: typography.fontSize, lineSpacing: typography.lineSpacing) }
    /// Extra leading in points for a size and line-spacing multiple.
    static func spacingPoints(fontSize: CGFloat, lineSpacing: CGFloat) -> CGFloat {
        fontSize * (lineSpacing - 1.0)
    }
    /// CJK inter-character spacing for the *unified* font size — the anchor /
    /// preview metric, read unchanged by `ReaderSettingsPanel`.
    var cjkLetterSpacing: CGFloat { typography.cjkSpacing ? typography.fontSize * 0.05 : 0 }
    #endif
}
