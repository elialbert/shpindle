// Readium EPUB progress uses the publication's whole-book progression for
// both seeking and displaying the position reported by the navigator.
#if canImport(UIKit)
import SwiftUI
import OSLog
@preconcurrency import ReadiumShared

enum ReadiumBottomChromeSeek {
    @MainActor
    static func target(fraction: Double, in publication: Publication) async -> ReadiumShared.Locator? {
        await publication.locate(progression: ReadingProgressBar.clampedProgress(fraction))
    }

    static func progress(from locator: ReadiumShared.Locator, previous: Double) -> Double {
        ReadingProgressBar.clampedProgress(locator.locations.totalProgression ?? previous)
    }

    static func percentage(_ fraction: Double) -> String {
        let progress = ReadingProgressBar.clampedProgress(fraction)
        return "\(Int((progress * 100).rounded()))%"
    }

    static func shouldShow(isChromeVisible: Bool, isReady: Bool, ttsIsIdle: Bool) -> Bool {
        isChromeVisible && isReady && ttsIsIdle
    }
}

extension ReadiumEPUBHost {
    var bottomChromeOverlay: some View {
        let percentage = ReadiumBottomChromeSeek.percentage(readingProgress)
        return ReaderBottomChrome(
            theme: settingsStore.theme,
            progress: .constant(readingProgress),
            onSeek: { seekBottomChrome(toFraction: $0) },
            leadingLabel: chromeChapterTitle ?? percentage,
            trailingLabel: percentage,
            seekPreviewLabel: ReadiumBottomChromeSeek.percentage,
            timeTrailingLabel: viewModel?.timeReadoutDisplay,
            bookFingerprintKey: fingerprint.canonicalKey,
            perBookBaseURL: ReaderContainerView.perBookSettingsBaseURL
        )
    }

    /// Whether the bottom chrome should be shown — ready + chrome-visible + TTS
    /// idle, matching every other host's `bottomOverlay` gate (Codex Gate-4 M2).
    var isBottomChromeVisible: Bool {
        let isReady: Bool = { if case .ready = viewModel?.state { return true } else { return false } }()
        let ttsIsIdle = (ttsService?.state ?? .idle) == .idle
        return ReadiumBottomChromeSeek.shouldShow(
            isChromeVisible: isChromeVisible, isReady: isReady, ttsIsIdle: ttsIsIdle)
    }

    @MainActor
    func updateBottomChrome(from locator: ReadiumShared.Locator) {
        readingProgress = ReadiumBottomChromeSeek.progress(from: locator, previous: readingProgress)
        let chapter = locator.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        chromeChapterTitle = chapter?.isEmpty == false ? chapter : nil
    }

    @MainActor
    func seekBottomChrome(toFraction fraction: Double) {
        guard case .ready(let publication) = viewModel?.state else { return }
        progressSeekTask?.cancel()
        progressSeekTask = Task {
            let target = await ReadiumBottomChromeSeek.target(fraction: fraction, in: publication)
            guard !Task.isCancelled else { return }
            guard let target else {
                Logger(subsystem: "com.vreader.app", category: "ReadiumEPUB")
                    .warning("Could not resolve the reading progress seek")
                return
            }
            navCommander.navigate(to: target)
        }
    }
}
#endif
