// Purpose: SwiftUI control bar for TTS playback controls.
// Shows play/pause/stop buttons and a speed slider. Appears at the bottom
// of the reader when TTS is active.
//
// Key decisions:
// - Accepts TTSService as Bindable for two-way rate binding.
// - Only visible when TTS state is not idle.
// - Speed slider range 0...TTSService.maxRate (0.5x...3x); see TTSService.utteranceRate.
// - Displays human-readable speed labels (0.5x, 1x, 2x mapped from rate).
// - Compact horizontal layout matching ReaderBottomOverlay style.
//
// @coordinates-with: TTSService.swift, ReaderContainerView.swift

import SwiftUI

/// Bottom bar with TTS playback controls (play/pause, stop, speed).
struct TTSControlBar: View {

    @Bindable var ttsService: TTSService
    let settingsStore: ReaderSettingsStore?

    var body: some View {
        HStack(spacing: 4) {
            // Play/Pause button
            Button {
                switch ttsService.state {
                case .speaking:
                    ttsService.pause()
                case .paused:
                    ttsService.resume()
                case .idle:
                    break  // Should not be visible when idle
                }
            } label: {
                Image(systemName: ttsService.state == .speaking ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(ttsService.state == .speaking ? "Pause" : "Resume")
            .accessibilityIdentifier("ttsPlayPauseButton")

            // Stop button
            Button {
                ttsService.stop()
            } label: {
                Image(systemName: "stop.fill")
                    .font(.title3)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            // Stop resets the read-aloud place: keep it clear of Pause.
            .padding(.horizontal, 12)
            .accessibilityLabel("Stop reading")
            .accessibilityIdentifier("ttsStopButton")

            // Voice picker (task 0115)
            Button {
                ttsService.isVoicePickerPresented = true
            } label: {
                Image(systemName: "person.wave.2")
                    .font(.title3)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Voice")
            .accessibilityIdentifier("ttsVoiceButton")

            #if DEBUG
            if TTSTestOverride.useMockSynthesizer {
                // Task 0158: UI tests fire the lock-screen toggle through this.
                Button("Remote") { ttsService.remote?.debugFireRemoteToggle() }
                    .font(.caption2)
                    .accessibilityLabel("Debug remote toggle")
            }
            #endif

            Spacer()

            // Speed label
            Text(Self.speedLabel(for: ttsService.rate))
                .font(.caption)
                .monospacedDigit()
                .foregroundColor(secondaryColor)
                .accessibilityIdentifier("ttsSpeedLabel")

            // Speed slider
            Slider(value: $ttsService.rate, in: 0.0...TTSService.maxRate, step: 0.05)
                .frame(minWidth: 60, maxWidth: 100)
                .accessibilityLabel("Speech speed")
                .accessibilityValue(Self.speedLabel(for: ttsService.rate))
                .accessibilityIdentifier("ttsSpeedSlider")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(backgroundColor)
        .accessibilityIdentifier("ttsControlBar")
    }

    // MARK: - Theme Colors

    // Feature #60 WI-11: `theme` is `ReaderThemeV2`; `subColor` is the
    // V2 token for secondary text. Fallback uses `ReaderThemeV2.default`.
    private var secondaryColor: Color {
        Color(settingsStore?.theme.subColor ?? ReaderThemeV2.default.subColor)
    }

    private var backgroundColor: Color {
        Color(settingsStore?.theme.backgroundColor ?? ReaderThemeV2.default.backgroundColor)
            .opacity(0.95)
    }

    // MARK: - Speed Label

    /// Converts the speed setting (0...maxRate) to a label: 0.5 + 1.5 * setting,
    /// so 0 = "0.5x" and `maxRate` = "3x".
    static func speedLabel(for rate: Float) -> String {
        let displaySpeed = min(3.0, 0.5 + Double(TTSService.clampRate(rate)) * 1.5)
        let rounded = (displaySpeed * 10).rounded() / 10
        if rounded == rounded.rounded() { return "\(Int(rounded))x" }
        return String(format: "%.1fx", rounded)
    }
}
