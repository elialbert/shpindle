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

    /// A fixed-layout spread shows two pages and reports one of them, so a jump
    /// to either must end the hold. This mirrors Readium's own pairing
    /// (`EPUBSpread.makeTwoPagesSpreads`): pages are walked in order, an
    /// unmarked first page of a fixed book is centered (alone), and two
    /// consecutive pages pair only when their position hints are
    /// left-then-right (LTR) or right-then-left (RTL); a missing hint defaults
    /// to the leading side. Returns nil when the target is alone, or when
    /// two-page presentation is not active (portrait / single page).
    static func spreadPartner(
        of target: String, in pages: [(href: String, page: String?)],
        isFixedLayout: Bool, isTwoPageLayout: Bool, isRTL: Bool
    ) -> String? {
        guard isFixedLayout, isTwoPageLayout else { return nil }
        let leading = isRTL ? "right" : "left"
        let trailing = isRTL ? "left" : "right"
        var index = 0
        while index < pages.count {
            var first = pages[index].page
            if index == 0, first == nil { first = "center" }
            if index + 1 < pages.count,
               (first ?? leading) == leading, (pages[index + 1].page ?? trailing) == trailing {
                if pages[index].href == target { return pages[index + 1].href }
                if pages[index + 1].href == target { return pages[index].href }
                index += 2
            } else {
                if pages[index].href == target { return nil }
                index += 1
            }
        }
        return nil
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
    private var navigatingHrefs: Set<String> = []
    private var target: (href: String, progression: Double)?
    /// True once `navigating` has asked Readium to move. Readium reports
    /// locations from a timer, so one from a superseded jump can arrive after
    /// the newer jump's lookup has finished; only reports after this jump
    /// started can be its own.
    private var jumpStarted = false
    private var navigatingPinsLabel = false
    /// Task 0234: after a Go to page landing, the page label keeps the
    /// requested fraction (Readium reports the visible column's start, which
    /// can read as the previous page) until the reader turns a page or scrubs.
    private(set) var pinnedLabelFraction: Double?
    private var pinnedAnchor: Double?
    private var pinnedAwaitingAnchor = false

    var previewProgress: Double? { dragProgress ?? pending?.fraction }

    mutating func handle(_ event: Event) -> Request? {
        switch event {
        case .dragged(let fraction):
            dragProgress = fraction
            if fraction != nil { clearPin() }
            return nil
        case .released(let fraction):
            dragProgress = nil
            clearPin()
            navigatingPinsLabel = false
            let request = Request(fraction: fraction)
            pending = request
            navigating = nil
            navigatingHrefs = []
            target = nil
            jumpStarted = false
            return request
        }
    }

    /// `targetHref` is the resolved target's resource, used to tell this
    /// jump's relocation from a late one belonging to a superseded jump.
    /// `alsoHrefs` are the other pages of the target's spread: a fixed-layout
    /// spread reports the left page's href even when the jump was to the right.
    /// `targetProgression` is the target's progression in its resource; with
    /// it, a relocation must show the target to end the hold.
    mutating func beginNavigation(
        _ request: Request, targetHref: String? = nil, targetProgression: Double? = nil,
        alsoHrefs: [String] = [], pinsLabel: Bool = false
    ) {
        if pending == request {
            navigating = request
            navigatingPinsLabel = pinsLabel
            navigatingHrefs = Set(([targetHref].compactMap { $0 }) + alsoHrefs)
            target = targetHref.flatMap { href in targetProgression.map { (href, $0) } }
            jumpStarted = false
        }
    }

    /// Called right before Readium is asked to move for `request`; from here
    /// on a matching relocation may end its hold.
    mutating func didStartJump(_ request: Request) {
        if navigating == request { jumpStarted = true }
    }

    /// A relocation ends the hold when this jump has started and it is in the
    /// target's resource (or either href is unknown). The landing is snapped
    /// to a page, so progress is deliberately not compared with the finger.
    /// `visible` is the navigator's visible progression range per resource
    /// href at this relocation: when known, it must contain the target. Readium
    /// can deliver a location computed before this jump started (it checks for
    /// idle only before computing), and in the same chapter only the visible
    /// range tells that stale report from this jump's landing. A relocation
    /// that is not this jump's landing is ignored; the seek task's fallback
    /// still clears the hold if no matching relocation ever arrives.
    mutating func didRelocate(
        href: String? = nil, visible: [String: ClosedRange<Double>]? = nil, progress: Double? = nil
    ) {
        noteProgress(progress)
        guard let navigating, jumpStarted else { return }
        if let href, !navigatingHrefs.isEmpty, !navigatingHrefs.contains(href) { return }
        if let visible, let target {
            let slack = 0.001  // Page edges are computed from scroll offsets.
            guard let range = visible[target.href],
                  range.lowerBound - slack <= target.progression,
                  target.progression <= range.upperBound + slack else { return }
        }
        pinLabel(for: navigating, anchor: progress)
        finish(navigating)
    }

    /// The jump's landing relocation arrived with nothing to match (the 2 s
    /// fallback): pin against whatever position is current.
    mutating func didLandWithoutRelocation(_ request: Request, progress: Double) {
        guard pending == request else { return }
        pinLabel(for: request, anchor: progress)
    }

    private mutating func pinLabel(for request: Request, anchor: Double?) {
        guard navigatingPinsLabel, pending == request else { return }
        pinnedLabelFraction = request.fraction
        pinnedAnchor = anchor
        pinnedAwaitingAnchor = anchor == nil
    }

    /// Any relocation to a different position than the landing is a user turn.
    mutating func noteProgress(_ progress: Double?) {
        guard pinnedLabelFraction != nil, let progress else { return }
        if pinnedAwaitingAnchor || pinnedAnchor == nil {
            pinnedAnchor = progress
            pinnedAwaitingAnchor = false
        } else if let anchor = pinnedAnchor, abs(progress - anchor) > 1e-6 {
            clearPin()
        }
    }

    private mutating func clearPin() {
        pinnedLabelFraction = nil
        pinnedAnchor = nil
        pinnedAwaitingAnchor = false
    }

    mutating func finish(_ request: Request) {
        guard pending == request else { return }
        pending = nil
        navigating = nil
        navigatingHrefs = []
        target = nil
        jumpStarted = false
    }
}

/// Holds the seek state outside the host's own state, so a drag tick
/// re-renders only `ReadiumBottomChromeOverlay` (which reads it), not the
/// host body and the navigator under it.
@MainActor @Observable
final class ReaderProgressSeekModel {
    var state = ReaderProgressSeekState()
}

/// The paged EPUB bottom chrome: labels follow the seek preview while dragging.
struct ReadiumBottomChromeOverlay: View {
    let theme: ReaderThemeV2
    let readingProgress: Double
    let hasReadingLocation: Bool
    let chapterTitle: String?
    let pageMap: ReaderPageMap?
    let seek: ReaderProgressSeekModel
    let onSeek: (Double) -> Void
    let bookFingerprintKey: String
    let linkHistory: ReadiumLinkHistoryRouter
    let onHistoryMove: (ReadiumHistoryDirection) -> Void
    var teammates = TeammateChromeState()
    var timeLeft: TimeLeftReadout?

    var body: some View {
        let preview = seek.state.previewProgress
        let labels = ReadiumBottomChromeSeek.labels(preview ?? readingProgress)
        let chapter = preview == nil ? chapterTitle : nil
        let pageMap = pageMap
        let pageTitle = pageMap?.title(
            forFraction: preview ?? seek.state.pinnedLabelFraction ?? readingProgress)
        let leadingBase = pageTitle ?? labels.read
        let loading = preview == nil && !hasReadingLocation
        let leadingLabel = loading
            ? ReaderMarginInfo.loadingText : chapter.map { "\(leadingBase) · \($0)" } ?? leadingBase
        let leadingAccessibility = loading
            ? ReaderMarginInfo.loadingAccessibilityText : chapter.map { "\(pageTitle ?? labels.readAccessibility), \($0)" }
            ?? pageTitle ?? labels.readAccessibility
        let seek = seek
        ReaderBottomChrome(
            theme: theme,
            progress: .constant(readingProgress),
            onSeek: onSeek,
            leadingLabel: leadingLabel,
            trailingLabel: loading ? "" : labels.remaining,
            seekPreview: ReaderScrubPreview(
                progress: preview,
                label: { pageMap?.title(forFraction: $0) ?? ReadiumBottomChromeSeek.labels($0).read },
                onDrag: { _ = seek.state.handle(.dragged($0)) }
            ),
            leadingAccessibilityLabel: leadingAccessibility,
            trailingAccessibilityLabel: loading ? "" : labels.remainingAccessibility,
            bookFingerprintKey: bookFingerprintKey,
            perBookBaseURL: ReaderContainerView.perBookSettingsBaseURL,
            linkHistoryControls: ReaderLinkHistoryControls(
                theme: theme, history: linkHistory, onMove: onHistoryMove
            ),
            timeLeftLabel: preview == nil ? timeLeft?.compact : nil,
            timeLeftAccessibilityLabel: timeLeft?.spoken,
            timeLeftIsEstimating: timeLeft?.isEstimating ?? false,
            goToPageEnabled: (pageMap?.count ?? 0) > 0,
            supportsInkDrawing: true,
            teammates: teammates
        )
        // Task 0152: the bar dims with the page in the Dark theme.
        .lowLightDimmed(.multiply, isActive: theme.supportsLowLight)
    }
}

extension ReadiumEPUBHost {
    /// Shows read and remaining progress for the current page or the active
    /// seek preview. The preview is read inside the overlay, not here.
    var bottomChromeOverlay: some View {
        ReadiumBottomChromeOverlay(
            theme: settingsStore.theme,
            readingProgress: readingProgress,
            hasReadingLocation: hasReadingLocation,
            chapterTitle: progressChapterTitle,
            pageMap: pageMap,
            seek: progressSeek,
            onSeek: { seekBottomChrome(toFraction: $0) },
            bookFingerprintKey: fingerprint.canonicalKey,
            linkHistory: navCommander.linkHistory,
            onHistoryMove: { navCommander.onHistoryMove?($0) },
            teammates: teammateChromeState,
            timeLeft: timeLeft
        )
    }

    var teammateChromeState: TeammateChromeState {
        teamPresence.chromeState(totalProgression: readingProgress, visible: navCommander.visibleProgressions?())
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
        hasReadingLocation = true
        // Task 0108: assign only on change, so a page turn within the same
        // minute does not touch view state again. Task 0120: the tracker also
        // holds the figure between refreshes (every second sample).
        let readout = navCommander.speedTracker.relocated(progress: readingProgress)
        if readout != timeLeft { timeLeft = readout }
        teamPresence.noteLocation(href: locator.href.string)
        progressSeek.state.didRelocate(
            href: locator.href.string, visible: navCommander.visibleProgressions?(),
            progress: readingProgress)
    }

    /// Hold the release target through lookup and navigation. Any rejection or
    /// cancellation drops only its own request and restores the actual position.
    @MainActor
    /// Task 0159: `.goToPage` (Go to page) always records Back; `.scrubber` only across chapters.
    func seekBottomChrome(toFraction fraction: Double, source: ReaderJumpSource = .scrubber) {
        guard let request = progressSeek.state.handle(.released(fraction)) else { return }
        let trace = ReaderPerformance(.scrubber)
        let previousTask = progressSeekTask
        previousTask?.cancel()
        progressSeekTask = Task {
            defer {
                trace.finish(completed: false)
                progressSeek.state.finish(request)
            }
            // Readium accepts one jump at a time. A superseded jump may still
            // be finishing even after its task is cancelled.
            await previousTask?.value
            guard !Task.isCancelled, case .ready(let publication) = viewModel?.state else { return }
            trace.mark("lookupStart")
            let target = await ReadiumBottomChromeSeek.target(fraction: request.fraction, in: publication)
            guard !Task.isCancelled else { return }
            guard let target else {
                TailLogger(subsystem: "com.elialbert.shpindle", category: "ReadiumEPUB")
                    .warning("Could not resolve the reading progress seek")
                return
            }
            trace.mark("lookupEnd")
            let spread = ReadiumBottomChromeSeek.spreadPartner(
                of: target.href.string,
                in: publication.readingOrder.map { ($0.href, $0.properties.page?.rawValue) },
                isFixedLayout: publication.metadata.layout == .fixed,
                isTwoPageLayout: navCommander.isTwoPageLayout?() ?? false,
                isRTL: [.rtl, .btt].contains(publication.metadata.readingProgression))
            progressSeek.state.beginNavigation(
                request, targetHref: target.href.string, targetProgression: target.locations.progression,
                alsoHrefs: spread.map { [$0] } ?? [], pinsLabel: source == .goToPage)
            let seek = progressSeek
            guard await navCommander.seek(to: target, source: source, performance: trace, willGo: {
                seek.state.didStartJump(request)
            }), !Task.isCancelled else { return }
            // Readium deduplicates location callbacks when a jump lands on the
            // same page. Allow the normal relocate to arrive before falling back.
            do {
                try await Task.sleep(for: .seconds(2))
            } catch {
                return  // Cancellation also restores the real position via defer.
            }
            seek.state.didLandWithoutRelocation(request, progress: readingProgress)
        }
    }
}
#endif
