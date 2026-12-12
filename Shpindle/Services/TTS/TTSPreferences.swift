// Purpose: UserDefaults-backed Read-aloud prefs (task 0115): chosen voice id per
// language, and the speech rate (previously memory-only).
//
// Key decisions:
// - Synced via ShpindexPrefCatalog (task 0119): `tts.voices` (device_type, the
//   voice map) and `tts.rate` (global). A synced voice id that is not installed
//   falls back silently to the best voice (TTSVoiceCatalog.resolve).
//
// @coordinates-with: TTSService.swift

import Foundation

struct TTSPreferences {
    static let voicesKey = "ttsVoiceIdentifiersByLanguage"
    static let rateKey = "ttsSpeechRate"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// Isolated, throwaway store for tests.
    static func ephemeral() -> TTSPreferences {
        let name = "tts-prefs-\(UUID().uuidString)"
        return TTSPreferences(defaults: UserDefaults(suiteName: name) ?? .standard)
    }

    var voiceIDsByLanguage: [String: String] {
        defaults.dictionary(forKey: Self.voicesKey) as? [String: String] ?? [:]
    }

    func voiceID(forLanguage code: String) -> String? {
        voiceIDsByLanguage[TTSVoiceCatalog.languageCode(code)]
    }

    func setVoiceID(_ id: String?, forLanguage code: String) {
        var map = voiceIDsByLanguage
        map[TTSVoiceCatalog.languageCode(code)] = id
        defaults.set(map, forKey: Self.voicesKey)
    }

    /// nil when never set.
    var rate: Float? {
        get { defaults.object(forKey: Self.rateKey) == nil ? nil : defaults.float(forKey: Self.rateKey) }
        nonmutating set {
            if let newValue { defaults.set(newValue, forKey: Self.rateKey) } else { defaults.removeObject(forKey: Self.rateKey) }
        }
    }
}
