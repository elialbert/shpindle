// Purpose: Value model + pure ranking rules for Read-aloud voices (task 0115).
// Keeps AVSpeechSynthesisVoice out of the logic so ranking, fallback and the
// "download better voices" hint are unit-testable against a mocked voice list.
//
// Key decisions:
// - Quality order is Premium > Enhanced > Default.
// - A book's language always sorts before other languages.
// - Novelty/Eloquence voices are hidden; Personal Voice only when authorised.
//
// @coordinates-with: TTSService.swift, TTSVoicePickerView.swift

import AVFoundation
import Foundation

enum TTSVoiceQuality: Int, Comparable, Sendable, CaseIterable {
    case `default` = 0
    case enhanced = 1
    case premium = 2

    static func < (lhs: TTSVoiceQuality, rhs: TTSVoiceQuality) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .premium: "Premium"
        case .enhanced: "Enhanced"
        case .default: "Default"
        }
    }
}

struct TTSVoice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    /// BCP-47 tag as reported by the system, e.g. "en-US".
    let language: String
    let quality: TTSVoiceQuality
    let isNovelty: Bool
    let isPersonalVoice: Bool

    init(
        id: String, name: String, language: String,
        quality: TTSVoiceQuality = .default, isNovelty: Bool = false, isPersonalVoice: Bool = false
    ) {
        self.id = id
        self.name = name
        self.language = language
        self.quality = quality
        self.isNovelty = isNovelty
        self.isPersonalVoice = isPersonalVoice
    }

    /// Primary language subtag, lowercased ("en-US" → "en").
    var languageCode: String { TTSVoiceCatalog.languageCode(language) }

    /// Localised region name ("United States"), when the tag has a region.
    var regionName: String? {
        let parts = language.replacingOccurrences(of: "_", with: "-").split(separator: "-")
        guard parts.count > 1 else { return nil }
        return Locale.current.localizedString(forRegionCode: String(parts[parts.count - 1]))
    }

    /// "Premium · United States"
    var detail: String {
        [quality.title, regionName].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Source of installed voices; mockable.
protocol TTSVoiceProviding {
    func installedVoices() -> [TTSVoice]
}

struct SystemTTSVoiceProvider: TTSVoiceProviding {
    func installedVoices() -> [TTSVoice] {
        // Never prompts: only reads the current status.
        let personalAuthorised = AVSpeechSynthesizer.personalVoiceAuthorizationStatus == .authorized
        return AVSpeechSynthesisVoice.speechVoices().compactMap { v in
            let personal = v.voiceTraits.contains(.isPersonalVoice)
            if personal && !personalAuthorised { return nil }
            let quality: TTSVoiceQuality
            switch v.quality {
            case .premium: quality = .premium
            case .enhanced: quality = .enhanced
            default: quality = .default
            }
            let id = v.identifier.lowercased()
            let novelty = v.voiceTraits.contains(.isNoveltyVoice)
                || id.hasPrefix("com.apple.speech.synthesis.voice.")
                || id.contains("eloquence")
            return TTSVoice(
                id: v.identifier, name: v.name, language: v.language, quality: quality,
                isNovelty: novelty, isPersonalVoice: personal)
        }
    }
}

enum TTSVoiceCatalog {
    static func languageCode(_ tag: String) -> String {
        let head = tag.replacingOccurrences(of: "_", with: "-").split(separator: "-").first
        return (head.map(String.init) ?? tag).lowercased()
    }

    /// Voices the picker may offer: novelty/Eloquence out. (Personal Voice is
    /// already dropped by the provider unless authorised.)
    static func selectable(_ voices: [TTSVoice]) -> [TTSVoice] {
        voices.filter { !$0.isNovelty }
    }

    /// Best installed voice for a language: Premium > Enhanced > Default;
    /// ties prefer the device's own region, then name/id for stability.
    static func best(
        forLanguage language: String, in voices: [TTSVoice], deviceRegionLanguage: String = Locale.current.identifier
    ) -> TTSVoice? {
        let code = languageCode(language)
        let region = deviceRegionLanguage.replacingOccurrences(of: "_", with: "-")
        return selectable(voices)
            .filter { $0.languageCode == code }
            .sorted { a, b in
                if a.quality != b.quality { return a.quality > b.quality }
                let aLocal = a.language.replacingOccurrences(of: "_", with: "-") == region
                let bLocal = b.language.replacingOccurrences(of: "_", with: "-") == region
                if aLocal != bLocal { return aLocal }
                return (a.name, a.id) < (b.name, b.id)
            }
            .first
    }

    struct Resolution: Equatable {
        let voice: TTSVoice?
        /// True when a saved id was supplied but is no longer installed.
        let savedVoiceMissing: Bool
    }

    /// Saved choice if still installed, otherwise the best voice (silently).
    static func resolve(
        savedID: String?, language: String, in voices: [TTSVoice],
        deviceRegionLanguage: String = Locale.current.identifier
    ) -> Resolution {
        if let savedID {
            if let hit = voices.first(where: { $0.id == savedID }) {
                return Resolution(voice: hit, savedVoiceMissing: false)
            }
            return Resolution(
                voice: best(forLanguage: language, in: voices, deviceRegionLanguage: deviceRegionLanguage),
                savedVoiceMissing: true)
        }
        return Resolution(
            voice: best(forLanguage: language, in: voices, deviceRegionLanguage: deviceRegionLanguage),
            savedVoiceMissing: false)
    }

    struct Group: Equatable {
        let quality: TTSVoiceQuality
        let voices: [TTSVoice]
    }

    /// Premium → Enhanced → Default, empty groups omitted, names sorted.
    static func grouped(_ voices: [TTSVoice]) -> [Group] {
        TTSVoiceQuality.allCases.sorted(by: >).compactMap { q in
            let vs = voices.filter { $0.quality == q }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
            return vs.isEmpty ? nil : Group(quality: q, voices: vs)
        }
    }

    /// Selectable voices split into the book's language and all others.
    static func split(_ voices: [TTSVoice], language: String) -> (matching: [TTSVoice], others: [TTSVoice]) {
        let code = languageCode(language)
        let all = selectable(voices)
        return (all.filter { $0.languageCode == code }, all.filter { $0.languageCode != code })
    }

    /// Hint shows only when nothing better than Default is installed for the language.
    static func showsDownloadHint(forLanguage language: String, in voices: [TTSVoice]) -> Bool {
        let code = languageCode(language)
        return !selectable(voices).contains { $0.languageCode == code && $0.quality > .default }
    }

    static let downloadHint = "Download higher-quality voices in Settings → Accessibility → Spoken Content → Voices"
}
