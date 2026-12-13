// Purpose: Read-aloud voice picker (task 0115), used from the TTS bar (sheet)
// and from Settings → Reading → Read aloud.
//
// Key decisions:
// - Book language first, grouped Premium → Enhanced → Default; other languages
//   under a disclosure. Novelty/Eloquence voices are filtered by TTSVoiceCatalog.
// - Choosing a voice stores it for that voice's own language.
// - Hint is text only; the Spoken Content page can't be deep-linked.
//
// @coordinates-with: TTSService.swift, TTSVoice.swift, TTSControlBar.swift, SettingsView.swift

import SwiftUI

struct TTSVoicePickerView: View {
    @Bindable var ttsService: TTSService
    /// Language whose voices are listed first (the book's, or the device's).
    let language: String
    @State private var showOthers = false

    var body: some View {
        let voices = ttsService.installedVoices
        let parts = TTSVoiceCatalog.split(voices, language: language)
        let saved = ttsService.savedVoiceID(forLanguage: language)
        let effective = ttsService.effectiveVoice(forLanguage: language)

        List {
            Section("Speed") {
                HStack {
                    Text(TTSControlBar.speedLabel(for: ttsService.rate))
                        .monospacedDigit()
                        .frame(minWidth: 48, alignment: .leading)
                        .accessibilityIdentifier("ttsSettingsSpeedLabel")
                    Slider(value: $ttsService.rate, in: 0.0...TTSService.maxRate, step: 0.05)
                        .accessibilityLabel("Speech speed")
                        .accessibilityValue(TTSControlBar.speedLabel(for: ttsService.rate))
                        .accessibilityIdentifier("ttsSettingsSpeedSlider")
                }
            }

            Section {
                Button {
                    ttsService.selectVoice(nil, forLanguage: language)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Automatic")
                            Text(effective.map { "Best installed: \($0.name)" } ?? "System default")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !voices.contains(where: { $0.id == saved }) {
                            Image(systemName: "checkmark").foregroundStyle(.tint)
                        }
                    }
                }
                .foregroundStyle(.primary)
                .accessibilityIdentifier("ttsVoiceAutomatic")
            } footer: {
                if TTSVoiceCatalog.showsDownloadHint(forLanguage: language, in: voices) {
                    Text(TTSVoiceCatalog.downloadHint)
                        .accessibilityIdentifier("ttsVoiceDownloadHint")
                }
            }

            ForEach(TTSVoiceCatalog.grouped(parts.matching), id: \.quality) { group in
                Section(group.quality.title) {
                    ForEach(group.voices) { row($0, selected: saved == $0.id, forLanguage: language) }
                }
            }

            if !parts.others.isEmpty {
                Section {
                    DisclosureGroup("Other languages", isExpanded: $showOthers) {
                        ForEach(TTSVoiceCatalog.grouped(parts.others), id: \.quality) { group in
                            Text(group.quality.title).font(.footnote).foregroundStyle(.secondary)
                            ForEach(group.voices) {
                                row($0, selected: ttsService.savedVoiceID(forLanguage: $0.language) == $0.id,
                                    forLanguage: $0.language)
                            }
                        }
                    }
                    .accessibilityIdentifier("ttsVoiceOtherLanguages")
                }
            }
        }
        .navigationTitle("Voice")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { ttsService.stopPreview() }
        .accessibilityIdentifier("ttsVoicePicker")
    }

    private func row(_ voice: TTSVoice, selected: Bool, forLanguage lang: String) -> some View {
        HStack {
            Button {
                ttsService.selectVoice(voice, forLanguage: lang)
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(voice.name)
                        Text(voice.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if selected { Image(systemName: "checkmark").foregroundStyle(.tint) }
                }
                .contentShape(Rectangle())
            }
            .foregroundStyle(.primary)
            .buttonStyle(.plain)
            Button {
                ttsService.preview(voice)
            } label: {
                Image(systemName: ttsService.previewingVoiceID == voice.id ? "stop.circle" : "play.circle")
                    .font(.title3)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(ttsService.previewingVoiceID == voice.id ? "Stop preview" : "Preview \(voice.name)")
            .accessibilityIdentifier("ttsVoicePreview-\(voice.id)")
        }
        .accessibilityIdentifier("ttsVoiceRow-\(voice.id)")
    }
}

/// Sheet wrapper used by the reader's TTS bar.
struct TTSVoicePickerSheet: View {
    let ttsService: TTSService
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TTSVoicePickerView(ttsService: ttsService, language: ttsService.activeLanguage)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
        }
        .presentationDetents([.medium, .large])
    }
}
