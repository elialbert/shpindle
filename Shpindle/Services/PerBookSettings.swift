// Purpose: Per-book reading settings override model and storage.
// Allows users to customize font size, theme, etc. for individual books
// while falling back to global settings for unset fields.
//
// Key decisions:
// - All override fields are Optional — nil means "inherit from global".
// - Stored as JSON files keyed by fingerprint at <baseURL>/<sanitizedKey>.json.
// - Pure value type + enum namespace for store functions — no singletons.
// - resolve() merges per-book overrides onto global ReaderSettingsStore values.
// - File-based storage keeps per-book settings isolated from UserDefaults.
//
// @coordinates-with: ReaderSettingsStore.swift, ReaderTheme.swift,
//   TypographySettings.swift, ReaderContainerView.swift

import Foundation

// MARK: - Override Model

/// Optional per-book overrides. nil fields inherit from global settings.
///
/// `Codable`'s synthesized `init(from:)` ignores unknown JSON keys, so an
/// older per-book file that still carries a `readingMode` key (feature #54
/// retired it) decodes harmlessly into this trimmed struct.
struct PerBookSettingsOverride: Codable, Sendable, Equatable {
    var fontSize: CGFloat?
    var fontName: String?
    var lineSpacing: CGFloat?
    var letterSpacing: CGFloat?
    var themeName: String?

    /// Feature #101: the persisted bottom-chrome metrics readout choice —
    /// `ReaderMetricsReadout.rawValue` ("pages"/"time"). Absent = pages.
    var metricsReadout: String?

    init(
        fontSize: CGFloat? = nil,
        fontName: String? = nil,
        lineSpacing: CGFloat? = nil,
        letterSpacing: CGFloat? = nil,
        themeName: String? = nil
    ) {
        self.fontSize = fontSize
        self.fontName = fontName
        self.lineSpacing = lineSpacing
        self.letterSpacing = letterSpacing
        self.themeName = themeName
    }

    /// Task 0231: true when the file holds display settings, i.e. the panel's
    /// "Custom settings for this book" is on. A file the bottom chrome wrote
    /// for `metricsReadout` alone is not a display override.
    var hasDisplayOverride: Bool {
        fontSize != nil || fontName != nil || lineSpacing != nil || letterSpacing != nil || themeName != nil
    }
}

// MARK: - Resolved Settings

/// Fully resolved settings — every field has a concrete value.
struct ResolvedSettings: Sendable, Equatable {
    let fontSize: CGFloat
    let fontName: String
    let lineSpacing: CGFloat
    let letterSpacing: CGFloat
    let themeName: String
}

// MARK: - Store

/// Namespace for per-book settings persistence and resolution.
enum PerBookSettingsStore {

    // MARK: - Read

    /// Returns the per-book override for the given fingerprint key, or nil if none saved.
    static func settings(for fingerprintKey: String, baseURL: URL) -> PerBookSettingsOverride? {
        let fileURL = fileURL(for: fingerprintKey, baseURL: baseURL)
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(PerBookSettingsOverride.self, from: data)
    }

    // MARK: - Write

    /// Saves a per-book override. Creates the storage directory if needed.
    /// Feature #101 (Gate-2 M2): the ONE shared read-modify-write seam —
    /// loads the book's current override (or an empty one), applies `mutate`,
    /// and saves. Callers never hand-merge the JSON, so a single-field write
    /// can't clobber sibling fields.
    static func update(
        for fingerprintKey: String,
        baseURL: URL,
        _ mutate: (inout PerBookSettingsOverride) -> Void
    ) throws {
        var current = settings(for: fingerprintKey, baseURL: baseURL)
            ?? PerBookSettingsOverride()
        mutate(&current)
        try save(current, for: fingerprintKey, baseURL: baseURL)
    }

    static func save(_ settings: PerBookSettingsOverride, for fingerprintKey: String, baseURL: URL) throws {
        try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(settings)
        try data.write(to: fileURL(for: fingerprintKey, baseURL: baseURL), options: .atomic)
    }

    // MARK: - Delete

    /// Removes the per-book override for the given fingerprint key.
    static func delete(for fingerprintKey: String, baseURL: URL) {
        let fileURL = fileURL(for: fingerprintKey, baseURL: baseURL)
        try? FileManager.default.removeItem(at: fileURL)
    }

    // MARK: - Resolution

    /// Merges per-book overrides onto global settings. nil fields fall back to global values.
    @MainActor
    static func resolve(perBook: PerBookSettingsOverride?, global: ReaderSettingsStore) -> ResolvedSettings {
        let globalFontName: String = global.typography.fontFamily.rawValue
        let globalLetterSpacing: CGFloat = global.typography.cjkSpacing
            ? global.typography.fontSize * 0.05
            : 0

        guard let perBook else {
            return ResolvedSettings(
                fontSize: global.typography.fontSize,
                fontName: globalFontName,
                lineSpacing: global.typography.lineSpacing,
                letterSpacing: globalLetterSpacing,
                themeName: global.theme.rawValue
            )
        }

        return ResolvedSettings(
            fontSize: perBook.fontSize ?? global.typography.fontSize,
            fontName: perBook.fontName ?? globalFontName,
            lineSpacing: perBook.lineSpacing ?? global.typography.lineSpacing,
            letterSpacing: perBook.letterSpacing ?? globalLetterSpacing,
            themeName: perBook.themeName ?? global.theme.rawValue
        )
    }

    // MARK: - Private

    /// Derives a safe filename from a fingerprint key by replacing colons with underscores.
    private static func fileURL(for fingerprintKey: String, baseURL: URL) -> URL {
        let safeName = fingerprintKey.replacingOccurrences(of: ":", with: "_")
        let fileName = safeName.isEmpty ? "_empty_key" : safeName
        return baseURL.appendingPathComponent("\(fileName).json")
    }
}

// MARK: - Live store (task 0231)

/// Keeps a book's display override and the reader's live `ReaderSettingsStore`
/// in step, so per-book edits never reach the global defaults.
extension PerBookSettingsStore {
    /// Reader open: applies the book's display override (if any) to the live
    /// store and marks the store per-book. Returns whether the book has one.
    @MainActor
    @discardableResult
    static func applyOnOpen(to store: ReaderSettingsStore, fingerprintKey: String, baseURL: URL) -> Bool {
        guard let perBook = settings(for: fingerprintKey, baseURL: baseURL), perBook.hasDisplayOverride else {
            return false
        }
        store.perBookOverrideActive = true
        store.applyResolvedSettings(resolve(perBook: perBook, global: store))
        return true
    }

    /// "Custom settings for this book" turned on, or a display setting changed
    /// while it is on: marks the store per-book and saves its display settings
    /// as the book's override, keeping the file's other fields (`metricsReadout`).
    @MainActor
    static func saveDisplaySnapshot(of store: ReaderSettingsStore, fingerprintKey: String, baseURL: URL) {
        store.perBookOverrideActive = true
        let typography = store.typography
        let themeName = store.theme.rawValue
        try? update(for: fingerprintKey, baseURL: baseURL) {
            $0.fontSize = typography.fontSize
            $0.fontName = typography.fontFamily.rawValue
            $0.lineSpacing = typography.lineSpacing
            $0.letterSpacing = typography.cjkSpacing ? typography.fontSize * 0.05 : 0
            $0.themeName = themeName
        }
    }

    /// "Custom settings for this book" turned off: drops the book's display
    /// settings (a `metricsReadout` choice stays) and puts the global defaults,
    /// untouched while the override was on, back in the live store.
    @MainActor
    static func removeDisplayOverride(from store: ReaderSettingsStore, fingerprintKey: String, baseURL: URL) {
        store.perBookOverrideActive = false
        if let readout = settings(for: fingerprintKey, baseURL: baseURL)?.metricsReadout {
            var kept = PerBookSettingsOverride()
            kept.metricsReadout = readout
            try? save(kept, for: fingerprintKey, baseURL: baseURL)
        } else {
            delete(for: fingerprintKey, baseURL: baseURL)
        }
        store.reconcileFromDefaults()
    }
}
