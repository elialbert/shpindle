// Purpose: Mount the shared bottom chrome for paged Readium EPUBs and use
// Readium's whole-book progression for both seeking and reporting position.
// The scrubber previews a drag and holds the released target until relocation.
//
// @coordinates-with: ReadiumEPUBHost.swift, ReadiumEPUBHost+Body.swift,
//   ReadiumEPUBHost+Navigation.swift, ReaderBottomChrome.swift, ReaderScrubber.swift
#if canImport(UIKit)
import SwiftUI
import OSLog
@preconcurrency import ReadiumShared

/// Converts between the bottom chrome readout and Readium's publication positions.
enum ReadiumBottomChromeSeek {
    /// Resolve a whole-book fraction using Readium's position map.
    @MainActor
    static func target(fraction: Double, in publication: Publication) async -> ReadiumShared.Locator? {
        await publication.locate(progression: ReadingProgressBar.clampedProgress(fraction))
    }

    /// Keep the last known whole-book progress if the locator lacks it.
    static func progress(from locator: ReadiumShared.Locator, previous: Double) -> Double {
        ReadingProgressBar.clampedProgress(locator.locations.totalProgression ?? previous)
    }

    static func labels(_ fraction: Double) -> (
        read: String, remaining: String, readAccessibility: String, remainingAccessibility: String
    ) {
        let progress = ReadingProgressBar.clampedProgress(fraction)
        let read = Int((progress * 100).rounded())
        let remaining = 100 - read
        return (
            read: "\(read)%",
            remaining: "\(remaining)% left",
            readAccessibility: "\(read) percent read",
            remainingAccessibility: "\(remaining) percent remaining"
        )
    }

    /// The shared chrome is visible only while the reader is ready and TTS is idle.
    static func shouldShow(isChromeVisible: Bool, isReady: Bool, ttsIsIdle: Bool) -> Bool {
        isChromeVisible && isReady && ttsIsIdle
    }
}

/// Tracks the drag preview independently of the current page and identifies
/// requests so a superseded seek cannot clear a newer release.
struct ReaderProgressSeekState {
    struct Request: Equatable {
        let id = UUID()
        let fraction: Double
    }

    enum Event {
        case dragged(Double?)
        case released(Double)
    }

    private var dragProgress: Double?
    private var pending: Request?
    private var navigating: Request?

    var previewProgress: Double? { dragProgress ?? pending?.fraction }

    mutating func handle(_ event: Event) -> Request? {
        switch event {
        case .dragged(let fraction):
            dragProgress = fraction
            return nil
        case .released(let fraction):
            dragProgress = nil
            let request = Request(fraction: fraction)
            pending = request
            navigating = nil
            return request
        }
    }

    mutating func beginNavigation(_ request: Request) {
        if pending == request { navigating = request }
    }

    /// How far a relocation may land from the target and still count as
    /// arriving at it (a page is coarser than a percent).
    static let landingTolerance = 0.02

    /// A relocation ends the hold only if it lands near the target; a late
    /// callback from a superseded jump lands elsewhere and is ignored (the
    /// seek task's fallback still clears the hold). `nil` progress accepts.
    mutating func didRelocate(progress: Double? = nil) {
        guard let navigating else { return }
        if let progress, abs(progress - navigating.fraction) > Self.landingTolerance { return }
        finish(navigating)
    }

    mutating func finish(_ request: Request) {
        guard pending == request else { return }
        pending = nil
        navigating = nil
    }
}

extension ReadiumEPUBHost {
    /// Shows read and remaining progress for the current page or the active seek preview.
    var bottomChromeOverlay: some View {
        let preview = progressSeekState.previewProgress
        let labels = ReadiumBottomChromeSeek.labels(preview ?? readingProgress)
        let chapter = preview == nil ? progressChapterTitle : nil
        let leadingLabel = chapter.map { "\(labels.read) · \($0)" } ?? labels.read
        let leadingAccessibility = chapter.map { "\(labels.readAccessibility), \($0)" }
            ?? labels.readAccessibility
        return ReaderBottomChrome(
            theme: settingsStore.theme,
            progress: .constant(readingProgress),
            onSeek: { seekBottomChrome(toFraction: $0) },
            leadingLabel: leadingLabel,
            trailingLabel: labels.remaining,
            seekPreview: ReaderScrubPreview(
                progress: preview,
                label: { ReadiumBottomChromeSeek.labels($0).read },
                onDrag: { _ = progressSeekState.handle(.dragged($0)) }
            ),
            leadingAccessibilityLabel: leadingAccessibility,
            trailingAccessibilityLabel: labels.remainingAccessibility,
            bookFingerprintKey: fingerprint.canonicalKey,
            perBookBaseURL: ReaderContainerView.perBookSettingsBaseURL,
            linkHistoryControls: ReaderLinkHistoryControls(
                theme: settingsStore.theme, history: navCommander.linkHistory,
                onMove: { navCommander.onHistoryMove?($0) }
            ),
            supportsInkDrawing: true
        )
    }

    /// Whether the bottom chrome should be shown — ready + chrome-visible + TTS
    /// idle, matching every other host's `bottomOverlay` gate (Codex Gate-4 M2).
    var isBottomChromeVisible: Bool {
        guard !isDrawModeActive else { return false }
        let isReady: Bool = { if case .ready = viewModel?.state { return true } else { return false } }()
        let ttsIsIdle = (ttsService?.state ?? .idle) == .idle
        return ReadiumBottomChromeSeek.shouldShow(
            isChromeVisible: isChromeVisible, isReady: isReady, ttsIsIdle: ttsIsIdle)
    }

    /// Task 0007: margin readouts show only in full screen (chrome hidden) once ready.
    var isMarginInfoVisible: Bool {
        guard !isChromeVisible, !isDrawModeActive, case .ready = viewModel?.state else { return false }
        return settingsStore.showMarginPercent || settingsStore.showMarginClock
    }

    /// Update the real page from the navigator and retire any submitted seek.
    @MainActor
    func updateBottomChrome(from locator: ReadiumShared.Locator) {
        readingProgress = ReadiumBottomChromeSeek.progress(from: locator, previous: readingProgress)
        progressSeekState.didRelocate(progress: readingProgress)
    }

    /// Hold the release target through lookup and navigation. Any rejection or
    /// cancellation drops only its own request and restores the actual position.
    @MainActor
    func seekBottomChrome(toFraction fraction: Double) {
        guard let request = progressSeekState.handle(.released(fraction)) else { return }
        let trace = ReaderPerformance(.scrubber)
        let previousTask = progressSeekTask
        previousTask?.cancel()
        progressSeekTask = Task {
            defer {
                trace.finish(completed: false)
                progressSeekState.finish(request)
            }
            // Readium accepts one jump at a time. A superseded jump may still
            // be finishing even after its task is cancelled.
            await previousTask?.value
            guard !Task.isCancelled, case .ready(let publication) = viewModel?.state else { return }
            trace.mark("lookupStart")
            let target = await ReadiumBottomChromeSeek.target(fraction: request.fraction, in: publication)
            guard !Task.isCancelled else { return }
            guard let target else {
                Logger(subsystem: "com.elialbert.shpindle", category: "ReadiumEPUB")
                    .warning("Could not resolve the reading progress seek")
                return
            }
            trace.mark("lookupEnd")
            progressSeekState.beginNavigation(request)
            guard await navCommander.seek(to: target, performance: trace), !Task.isCancelled else { return }
            // Readium deduplicates location callbacks when a jump lands on the
            // same page. Allow the normal relocate to arrive before falling back.
            do {
                try await Task.sleep(for: .seconds(2))
            } catch {
                return  // Cancellation also restores the real position via defer.
            }
        }
    }
}
#endif
