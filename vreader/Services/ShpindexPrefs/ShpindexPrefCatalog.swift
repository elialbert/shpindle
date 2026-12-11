// Purpose: Task 0111 — which local preferences sync with Shpindex (§23), under
// which dotted key and scope, and how each one is read from and written to
// UserDefaults. The catalog is the single mapping table; the sync engine never
// touches a UserDefaults key that is not listed here.
//
// Key decisions:
// - Size/layout keys use `device_type:<phone|tablet>`; everything else `global`
//   (owner decision 2026-12-10, spec §23.3).
// - Keep-awake and every "brightness" setting stay local (§23.3 "Never synced").
//   A key whose last segment is never-synced is refused here and by the engine.
// - Values from the server are untrusted: each decoder checks type and range
//   and returns nil ("treat as absent", §23.3) for anything else.
//
// @coordinates-with: ShpindexPrefsState.swift, ShpindexPrefsSync.swift,
//   ReaderSettingsStore.swift, LibraryViewModel.swift, TeamPresenceController.swift

import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Which entries a synced key lives in (§23.2).
enum ShpindexPrefScopeKind: Sendable, Equatable {
    case global
    case deviceType
}

/// The device type used for `device_type:<t>` scopes.
enum ShpindexPrefDeviceType: String, Sendable, Equatable {
    case phone
    case tablet

    var scope: String { "device_type:\(rawValue)" }

    #if canImport(UIKit)
    /// `.phone` → phone; `.pad`, Mac Catalyst, visionOS and anything else → tablet.
    static func from(_ idiom: UIUserInterfaceIdiom) -> ShpindexPrefDeviceType {
        idiom == .phone ? .phone : .tablet
    }

    @MainActor static var current: ShpindexPrefDeviceType { from(UIDevice.current.userInterfaceIdiom) }
    #endif
}

/// One synced preference.
struct ShpindexPrefDescriptor: Sendable {
    /// §23 dotted key, e.g. `reader.theme`.
    let key: String
    let scopeKind: ShpindexPrefScopeKind
    /// The value the app uses when nothing is stored (wire form).
    let defaultValue: ShpindexJSONValue
    /// UserDefaults keys this preference reads or writes (for change detection/docs).
    let defaultsKeys: [String]
    /// The current local value in wire form (the default when unset).
    let read: @Sendable (UserDefaults) -> ShpindexJSONValue
    /// Checks a wire value; nil when its type or range is unexpected.
    let validate: @Sendable (ShpindexJSONValue) -> ShpindexJSONValue?
    /// Writes a validated wire value into UserDefaults.
    let write: @Sendable (ShpindexJSONValue, UserDefaults) -> Void

    func scope(for deviceType: ShpindexPrefDeviceType) -> String {
        scopeKind == .global ? "global" : deviceType.scope
    }

    /// Scopes read in order for this device (§23.3): own device type, then global,
    /// for every key — another client may store a device-type override of a key
    /// this app writes globally (review #119 finding 9).
    func lookupScopes(for deviceType: ShpindexPrefDeviceType) -> [String] {
        [deviceType.scope, "global"]
    }
}

@MainActor
enum ShpindexPrefCatalog {
    /// Last key segments the server refuses and the app never sends (§23.3).
    nonisolated static let neverSyncedLastSegments: Set<String> = ["keep_awake", "brightness", "screen_brightness"]

    /// Local settings deliberately kept off the server, with the reason (report/docs).
    static let localOnlyDefaultsKeys: [String: String] = [
        ReaderSettingsStore.keepScreenAwakeKey: "keep-awake: one physical device (owner decision, §23.3)",
        ReaderSettingsStore.epubTextBrightnessOffsetKey: "text brightness: a brightness setting (owner decision)",
        ReaderSettingsStore.useCustomBackgroundKey: "custom background: the photo file is on this device only",
        ReaderSettingsStore.backgroundOpacityKey: "custom background opacity: goes with the local photo",
        ShpindexPrefsSync.enabledKey: "the Sync settings toggle itself is per device",
    ]

    nonisolated static func isNeverSynced(_ key: String) -> Bool {
        guard let last = key.split(separator: ".").last else { return false }
        return neverSyncedLastSegments.contains(String(last))
    }

    /// §23.2 key grammar: lowercase dotted, two or more segments, at most 128 chars.
    nonisolated static func isValidKey(_ key: String) -> Bool {
        guard key.count <= 128, key.unicodeScalars.allSatisfy({ $0.isASCII }) else { return false }
        let parts = key.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2, let first = parts.first?.first, ("a"..."z").contains(first) else { return false }
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789_")
        return parts.allSatisfy { !$0.isEmpty && $0.allSatisfy { allowed.contains($0) } }
    }

    static let all: [ShpindexPrefDescriptor] = [
        // MARK: reader, global
        enumString(
            "reader.theme", .global, defaultsKey: ReaderSettingsStore.themeKey,
            default: ReaderThemeV2.default.rawValue,
            decodeLocal: { ReaderThemeV2(legacyOrNew: $0).rawValue },
            accept: { ReaderThemeV2(rawValue: $0) != nil }
        ),
        typography("reader.font_family", .global, default: .string(TypographySettings.defaultFontFamily.rawValue),
                   get: { .string($0.fontFamily.rawValue) },
                   set: { value, typo in
                       guard case .string(let raw) = value, let family = ReaderFontFamily(rawValue: raw) else { return nil }
                       typo.fontFamily = family
                       return value
                   }),
        typography("reader.cjk_spacing", .global, default: .bool(false),
                   get: { .bool($0.cjkSpacing) },
                   set: { value, typo in
                       guard case .bool(let flag) = value else { return nil }
                       typo.cjkSpacing = flag
                       return value
                   }),
        enumString(
            "reader.chinese_conversion", .global, defaultsKey: ReaderSettingsStore.chineseConversionKey,
            default: ChineseConversionDirection.none.rawValue,
            decodeLocal: { ChineseConversionDirection(rawValue: $0 ?? "")?.rawValue ?? ChineseConversionDirection.none.rawValue },
            accept: { ChineseConversionDirection(rawValue: $0) != nil }
        ),
        bool("reader.show_progress", defaultsKey: ReaderSettingsStore.showMarginPercentKey, default: true),
        bool("reader.show_clock", defaultsKey: ReaderSettingsStore.showMarginClockKey, default: true),
        bool("reader.show_time_left", defaultsKey: ReaderSettingsStore.showTimeLeftKey, default: false),
        bool("reader.haptic_page_turn", defaultsKey: ReaderSettingsStore.hapticOnPageTurnKey, default: false),

        // MARK: reader, per device type (size/layout)
        typography("reader.font_size", .deviceType, default: number(Double(TypographySettings.defaultFontSize)),
                   get: { number(Double($0.fontSize)) },
                   set: { value, typo in
                       guard let size = value.doubleValue, size.isFinite,
                             TypographySettings.fontSizeRange.contains(CGFloat(size)) else { return nil }
                       typo.fontSize = CGFloat(size)
                       return number(size)
                   }),
        typography("reader.line_spacing", .deviceType, default: number(Double(TypographySettings.defaultLineSpacing)),
                   get: { number(Double($0.lineSpacing)) },
                   set: { value, typo in
                       guard let spacing = value.doubleValue, spacing.isFinite,
                             TypographySettings.lineSpacingRange.contains(CGFloat(spacing)) else { return nil }
                       typo.lineSpacing = CGFloat(spacing)
                       return number(spacing)
                   }),
        // §23.3 names the values paged/scrolled; the app stores paged/scroll.
        pageLayout(defaultsKey: ReaderSettingsStore.epubLayoutKey),

        // MARK: library and sync, global
        enumString(
            "library.sort", .global, defaultsKey: LibraryViewModel.sortOrderKey,
            default: LibrarySortOrder.title.rawValue,
            decodeLocal: { LibrarySortOrder(rawValue: $0 ?? "")?.rawValue ?? LibrarySortOrder.title.rawValue },
            accept: { LibrarySortOrder(rawValue: $0) != nil }
        ),
        enumString(
            "library.view_mode", .global, defaultsKey: LibraryViewModel.viewModeKey,
            default: LibraryViewMode.grid.rawValue,
            decodeLocal: { LibraryViewMode(rawValue: $0 ?? "")?.rawValue ?? LibraryViewMode.grid.rawValue },
            accept: { LibraryViewMode(rawValue: $0) != nil }
        ),
        bool("library.auto_download", defaultsKey: ShpindexSyncCoordinator.restoreEnabledKey, default: true),
        bool("team.show_teammates", defaultsKey: TeamPresenceController.enabledKey, default: true),

        // MARK: read aloud (task 0119)
        ttsRate(),
        ttsVoices(),
    ]

    static func descriptor(for key: String) -> ShpindexPrefDescriptor? {
        all.first { $0.key == key }
    }

    // MARK: - Builders

    /// JSON number in canonical form: integral values as ints, so 17 and 17.0 compare equal.
    nonisolated static func number(_ value: Double) -> ShpindexJSONValue {
        if value.isFinite, value.rounded() == value, abs(value) < 1e15 { return .int(Int64(value)) }
        return .double(value)
    }

    /// §23.3 names the values paged/scrolled; the app stores paged/scroll.
    private static func pageLayout(defaultsKey: String) -> ShpindexPrefDescriptor {
        ShpindexPrefDescriptor(
            key: "reader.page_layout", scopeKind: .deviceType, defaultValue: .string("scrolled"),
            defaultsKeys: [defaultsKey],
            read: { defaults in
                let layout = EPUBLayoutPreference(rawValue: defaults.string(forKey: defaultsKey) ?? "") ?? .scroll
                return .string(layout == .paged ? "paged" : "scrolled")
            },
            validate: { value in
                guard case .string(let raw) = value, raw == "paged" || raw == "scrolled" else { return nil }
                return value
            },
            write: { value, defaults in
                guard case .string(let raw) = value else { return }
                let layout: EPUBLayoutPreference = raw == "paged" ? .paged : .scroll
                defaults.set(layout.rawValue, forKey: defaultsKey)
            }
        )
    }

    /// Read-aloud speech rate, global, 0...1.67 (3x; older clients clamp to 1) rounded to two decimals on the wire so
    /// a Float round-trips identically on every device.
    private static func ttsRate() -> ShpindexPrefDescriptor {
        let key = TTSPreferences.rateKey
        let def = 0.5
        return ShpindexPrefDescriptor(
            key: "tts.rate", scopeKind: .global, defaultValue: number(def), defaultsKeys: [key],
            read: { defaults in
                guard defaults.object(forKey: key) != nil else { return number(def) }
                return number((Double(defaults.float(forKey: key)) * 100).rounded() / 100)
            },
            validate: { value in
                guard let rate = value.doubleValue, rate.isFinite, (0.0...1.67).contains(rate) else { return nil }
                return number((rate * 100).rounded() / 100)
            },
            write: { value, defaults in
                guard let rate = value.doubleValue, rate.isFinite, (0.0...1.67).contains(rate) else { return }
                defaults.set(Float(rate), forKey: key)
            }
        )
    }

    nonisolated private static let ttsMaxVoices = 64

    nonisolated private static func cleanVoices(_ value: ShpindexJSONValue) -> [String: String]? {
        guard case .object(let fields) = value, fields.count <= ttsMaxVoices else { return nil }
        var map: [String: String] = [:]
        for (language, entry) in fields {
            guard case .string(let id) = entry, !language.isEmpty, language.count <= 16,
                  !id.isEmpty, id.count <= 256 else { return nil }
            map[language] = id
        }
        guard voicesWire(map).encodedSize <= ShpindexPrefsState.maxValueBytes else { return nil }
        return map
    }

    /// The outgoing wire map: the whole local map when it fits the server's value
    /// limit, otherwise the first entries (by language code) that fit. Local
    /// preferences are never trimmed, only what is sent.
    nonisolated private static func fittingVoices(_ stored: [String: String]) -> [String: String] {
        var map: [String: String] = [:]
        for language in stored.keys.sorted().prefix(ttsMaxVoices) {
            guard let id = stored[language], !language.isEmpty, language.count <= 16,
                  !id.isEmpty, id.count <= 256 else { continue }
            map[language] = id
            if voicesWire(map).encodedSize > ShpindexPrefsState.maxValueBytes { map[language] = nil }
        }
        return map
    }

    nonisolated private static func voicesWire(_ map: [String: String]) -> ShpindexJSONValue {
        .object(map.mapValues { .string($0) })
    }

    /// Chosen read-aloud voice per language: an object `{ "en": "<voice id>" }`.
    /// Device-type scoped because installed voices differ per device. A voice id
    /// that is not installed here is handled at use time (TTSVoiceCatalog.resolve
    /// falls back silently to the best installed voice).
    private static func ttsVoices() -> ShpindexPrefDescriptor {
        let key = TTSPreferences.voicesKey
        return ShpindexPrefDescriptor(
            key: "tts.voices", scopeKind: .deviceType, defaultValue: .object([:]), defaultsKeys: [key],
            read: { defaults in
                let stored = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
                return voicesWire(fittingVoices(stored))
            },
            validate: { value in cleanVoices(value).map(voicesWire) },
            write: { value, defaults in
                guard let map = cleanVoices(value) else { return }
                if map.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(map, forKey: key) }
            }
        )
    }

    private static func bool(_ key: String, defaultsKey: String, default def: Bool) -> ShpindexPrefDescriptor {
        ShpindexPrefDescriptor(
            key: key, scopeKind: .global, defaultValue: .bool(def), defaultsKeys: [defaultsKey],
            read: { .bool(($0.object(forKey: defaultsKey) as? Bool) ?? def) },
            validate: { value in
                if case .bool = value { return value }
                return nil
            },
            write: { value, defaults in
                guard case .bool(let flag) = value else { return }
                defaults.set(flag, forKey: defaultsKey)
            }
        )
    }

    private static func enumString(
        _ key: String, _ scope: ShpindexPrefScopeKind, defaultsKey: String, default def: String,
        decodeLocal: @escaping @Sendable (String?) -> String, accept: @escaping @Sendable (String) -> Bool
    ) -> ShpindexPrefDescriptor {
        ShpindexPrefDescriptor(
            key: key, scopeKind: scope, defaultValue: .string(def), defaultsKeys: [defaultsKey],
            read: { .string(decodeLocal($0.string(forKey: defaultsKey))) },
            validate: { value in
                guard case .string(let raw) = value, raw.count <= 64, accept(raw) else { return nil }
                return value
            },
            write: { value, defaults in
                guard case .string(let raw) = value else { return }
                defaults.set(raw, forKey: defaultsKey)
            }
        )
    }

    /// A field of the `readerTypography` JSON blob. `set` mutates the settings and
    /// returns the canonical value, or nil when the wire value is not acceptable.
    private static func typography(
        _ key: String, _ scope: ShpindexPrefScopeKind, default def: ShpindexJSONValue,
        get: @escaping @Sendable (TypographySettings) -> ShpindexJSONValue,
        set: @escaping @Sendable (ShpindexJSONValue, inout TypographySettings) -> ShpindexJSONValue?
    ) -> ShpindexPrefDescriptor {
        let blobKey = ReaderSettingsStore.typographyKey
        return ShpindexPrefDescriptor(
            key: key, scopeKind: scope, defaultValue: def, defaultsKeys: [blobKey],
            read: { get(loadTypography($0, key: blobKey)) },
            validate: { value in
                var scratch = TypographySettings()
                return set(value, &scratch)
            },
            write: { value, defaults in
                var typo = loadTypography(defaults, key: blobKey)
                guard set(value, &typo) != nil, let data = try? JSONEncoder().encode(typo) else { return }
                defaults.set(data, forKey: blobKey)
            }
        )
    }

    nonisolated private static func loadTypography(_ defaults: UserDefaults, key: String) -> TypographySettings {
        guard let data = defaults.data(forKey: key), data.count < 4_096,
              let parsed = try? JSONDecoder().decode(TypographySettings.self, from: data) else {
            return TypographySettings()
        }
        return parsed
    }
}

extension ShpindexJSONValue {
    var doubleValue: Double? {
        switch self {
        case .int(let value): return Double(value)
        case .double(let value): return value
        default: return nil
        }
    }

    /// Compact UTF-8 JSON size and nesting depth, for §23.2 limits.
    var encodedSize: Int { (try? JSONEncoder().encode(self).count) ?? Int.max }

    var nestingDepth: Int {
        switch self {
        case .array(let items): return 1 + (items.map(\.nestingDepth).max() ?? 0)
        case .object(let fields): return 1 + (fields.values.map(\.nestingDepth).max() ?? 0)
        default: return 0
        }
    }
}
