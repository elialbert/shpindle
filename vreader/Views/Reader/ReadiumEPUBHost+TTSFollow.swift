// Purpose: Feature #42 WI-10b — TTS speaking-position FOLLOW wiring for the
// Readium EPUB host. TTS already plays renderer-agnostically (WI-10); this slice
// makes the navigator AUTO-ADVANCE so the spoken text stays on screen, mirroring
// the "keep the current sentence visible" intent (the Foliate AZW3 path does it
// via its own
// JS). Readium owns its spine WebViews, so the follow drives the navigator's
// `go(to:)` (through the already-wired `navCommander`) rather than scrolling a
// WebView directly.
//
// Pipeline:
//   ttsService.currentOffsetUTF16 (flat UTF-16 into the concatenated spine text)
//     → ReadiumTTSFollowMapper.locate(offset:) → (spine href, intra fraction)
//     → throttle (shouldFollow vs last-followed target)
//     → ReadiumEPUBReaderViewModel.readiumLocator(fromVReader:spineHrefs:) (href
//       resolution + RelativeURL + Locations(progression:))
//     → navCommander.navigate(to:) → coordinator → navigator.go(to:)
//
// CRITICAL alignment: the per-spine offset table is built from the SAME spine
// text the TTS engine reads — `EPUBTextExtractor.stripHTML` + trim, skip empties,
// join "\n\n" — via `ReaderTTSTextLoader`. We reuse the
// host's already-open `epubParser` + `epubSpineHrefs` to extract that
// text off-main, so the index matches the engine's offsets. If the index were
// built from a different stripper the offsets would drift and the follow would mis-land.
//
// Follow only when: TTS state == .speaking AND a mapper is built for THIS book.
// Stops following on pause/stop (the offset stops advancing; on stop the engine
// resets the offset to 0, which the throttle treats as a backward jump but the
// `.speaking` guard suppresses). The observers are torn down with the host body.
//
// SwiftUI `@State` cannot live in an extension, so the stored follow state lives
// on `ReadiumEPUBHost` (in `ReadiumEPUBHost.swift`); this file owns the build +
// follow methods + the observers modifier.
//
// @coordinates-with: ReadiumEPUBHost.swift, ReadiumTTSFollowMapper.swift,
//   ReadiumEPUBReaderViewModel+Navigation.swift, ReadiumNavCommander (in
//   ReadiumEPUBHost+Navigation.swift), ReaderTTSTextLoader.swift,
//   EPUBTextExtractor.swift, TTSService.swift

#if canImport(UIKit)
import SwiftUI
import ReadiumShared
import ReadiumNavigator
import OSLog

extension ReadiumEPUBHost {

    private static let ttsFollowLog = Logger(
        subsystem: "com.elialbert.shpindle", category: "ReadiumTTSFollow"
    )

    /// Intra-spine fraction drift past which an in-chapter spoken position is
    /// re-navigated. A spine (href) change always follows regardless. ~1/12 of a
    /// chapter keeps the spoken text on screen without driving the navigator on
    /// every `willSpeakRange` word callback (the legacy TXT path re-scrolls per
    /// sentence; a web navigator is coarsened here to avoid thrash).
    private var ttsFollowFractionThreshold: Double { 0.08 }

    /// Builds the per-spine follow offset table from the host's already-open
    /// `epubParser` (`EPUBParser` + OPF-relative spine). The extraction + strip runs OFF the main actor via the mapper's
    /// `nonisolated` builder (Gate-4 round-1 Medium: a per-spine `stripHTML` walk
    /// over a large CJK book must not block the UI). It replicates the TTS feed
    /// exactly — `EPUBTextExtractor.stripHTML` (the whitespace-collapsing variant
    /// `ReaderTTSTextLoader` uses),
    /// trimmed, empties skipped. Idempotent — an already-built mapper is kept; only
    /// the final `@State` assignment lands on `@MainActor`.
    func buildTTSFollowMapperIfNeeded() async {
        guard ttsService != nil else { return }
        guard ttsFollowMapper == nil else { return }
        guard let parser = epubParser, !epubSpineHrefs.isEmpty else { return }
        let entries = await ReadiumTTSFollowMapper.buildEntries(
            spineHrefs: epubSpineHrefs, parser: parser
        )
        // Re-check after the off-main hop: a concurrent build (or teardown) may
        // have set the mapper already.
        guard ttsFollowMapper == nil else { return }
        ttsFollowMapper = ReadiumTTSFollowMapper(entries: entries)
        if let mapper = ttsFollowMapper {
            ttsService?.remote?.chapterLabel = { offset in
                mapper.sectionPosition(offset: offset).map { "Section \($0.index) of \($0.count)" }
            }
            ttsService?.remote?.offsetChanged()
        }
        Self.ttsFollowLog.info("built TTS follow map: \(entries.count, privacy: .public) non-empty spines")
    }

    /// Handles a TTS offset change: maps the flat offset → (href, fraction), runs
    /// the throttle, and (if it should follow) drives the navigator via
    /// `navCommander`. No-op unless TTS is speaking and a mapper exists. The
    /// publication's reading-order hrefs resolve the OPF-relative spine href onto
    /// Readium's container-relative form (the WI-9a jump path's exact mapping).
    ///
    /// Task 0126: forward only. Until the first follow of a session the floor is
    /// the page on screen, so starting read aloud never moves the reader, and a
    /// spoken position behind the last followed one never pulls it back. The
    /// first move of a session records where reading started for the link-history
    /// Back pill.
    func handleTTSOffsetChange(_ offset: Int, spineHrefs: [String]) {
        guard let tts = ttsService, tts.state == .speaking else { return }
        guard let mapper = ttsFollowMapper, !mapper.isEmpty else { return }
        guard let target = mapper.locate(offset: offset) else { return }
        let floor = lastFollowedTTSTarget ?? shownTTSTarget()
        guard mapper.shouldFollow(
            from: floor,
            to: target,
            fractionThreshold: ttsFollowFractionThreshold
        ) else { return }

        // Build a minimal vreader Locator (href + progression) and map it onto a
        // Readium Locator via the same WI-9a resolution the jump path uses.
        let vLocator = Locator(
            bookFingerprint: fingerprint,
            href: target.href,
            progression: target.fraction,
            totalProgression: nil, cfi: nil, page: nil,
            charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil
        )
        guard let readiumLocator = ReadiumEPUBReaderViewModel.readiumLocator(
            fromVReader: vLocator, spineHrefs: spineHrefs
        ) else { return }
        if lastFollowedTTSTarget == nil, let origin = lastKnownReadiumLocator {
            navCommander.linkHistory.recordDeparture(from: origin)
        }
        lastFollowedTTSTarget = target
        navCommander.navigate(to: readiumLocator)
        Self.ttsFollowLog.info(
            "follow nav: offset=\(offset, privacy: .public) → href=\(target.href, privacy: .public) frac=\(target.fraction, privacy: .public)"
        )
    }

    /// The page on screen as a follow target (OPF spine href + progression), or
    /// nil before the first relocate.
    func shownTTSTarget() -> ReadiumTTSFollowMapper.Target? {
        guard let shown = lastKnownReadiumLocator,
              let href = currentVReaderLocator(from: shown)?.href else { return nil }
        let progression = shown.locations.progression.flatMap { $0.isFinite ? $0 : nil } ?? 0
        return (href: href, fraction: progression)
    }

    /// Task 0126: where read aloud should start on the page on screen. The
    /// navigator's first visible block supplies the text there; the relocate's
    /// progression places it within the chapter.
    func readAloudStartAnchor() async -> TTSStartAnchor? {
        let visible = await navCommander.firstVisibleTextLocator?()
        guard let shown = shownTTSTarget() else { return nil }
        let visibleHref = visible.flatMap { currentVReaderLocator(from: $0)?.href }
        return TTSStartAnchor(
            href: shown.href, progression: shown.fraction,
            quote: visibleHref == shown.href ? visible?.text.highlight : nil)
    }

    /// Task 0126: the anchor for Read on a selection: its chapter, position and
    /// quote (with the text before it to tell repeated phrases apart).
    func readAloudAnchor(for selection: Selection) -> TTSStartAnchor? {
        guard let href = currentVReaderLocator(from: selection.locator)?.href,
              epubSpineHrefs.contains(href) else { return nil }
        return TTSStartAnchor(
            href: href,
            progression: selection.locator.locations.progression,
            quote: selection.locator.text.highlight,
            quoteBefore: selection.locator.text.before)
    }

    /// Resets the follow cursor so a fresh play session re-navigates from its
    /// first spoken position (otherwise a restart at a position close to where the
    /// last session stopped would be throttled away).
    func resetTTSFollowCursor() {
        lastFollowedTTSTarget = nil
    }

    /// Wraps `wrapped` with the TTS-follow `.onChange` observers. Kept here (not in
    /// the host body) for the host's 300-line budget — mirrors `+Highlights`'
    /// `highlightObservers`. `spineHrefs` is the publication's container-relative
    /// reading-order, captured in the `.ready` case where the publication is bound.
    /// Implemented as a `some View` helper (not a `ViewModifier` struct) so the
    /// `.onChange` chain type-checks against a concrete `View` rather than the
    /// `ViewModifier.Content` existential (Swift fails the conformance otherwise).
    @MainActor @ViewBuilder
    func ttsFollowObservers<V: View>(_ wrapped: V, spineHrefs: [String]) -> some View {
        wrapped
            // Gate-4 round-1 Medium: if TTS is ALREADY speaking when this `.ready`
            // navigator mounts (e.g. the host re-mounted mid-playback), the
            // `.onChange(of: state)` below never fires — so build the mapper +
            // follow the current position here at mount. `.task` runs once when the
            // navigator appears; cancelled on disappear (no leak).
            .task {
                // Task 0126: read aloud asks this host where the page on screen starts.
                ttsService?.startAnchorProvider = { await readAloudStartAnchor() }
                guard ttsService?.state == .speaking else { return }
                resetTTSFollowCursor()
                await buildTTSFollowMapperIfNeeded()
                if let offset = ttsService?.currentOffsetUTF16 {
                    handleTTSOffsetChange(offset, spineHrefs: spineHrefs)
                }
            }
            .onChange(of: ttsService?.state) { _, newState in
                if newState == .speaking {
                    resetTTSFollowCursor()
                    Task { await buildTTSFollowMapperIfNeeded() }
                } else if newState == .idle || newState == nil {
                    resetTTSFollowCursor()
                }
                // `.paused` keeps the cursor — resume continues following.
            }
            // Task 0126: a new start (Read aloud, or Read on a selection, possibly
            // while already speaking) follows on from the page now on screen.
            .onChange(of: ttsService?.readingStartRevision) { _, _ in
                resetTTSFollowCursor()
                #if DEBUG
                if let tts = ttsService {
                    ReaderRenderRecorder.readAloud(
                        "start", offset: tts.currentOffsetUTF16, length: tts.textLengthUTF16)
                }
                #endif
            }
            .onDisappear { ttsService?.startAnchorProvider = nil }
            // Task 0116: pages may not have followed while the app was backgrounded
            // (web views throttle); catch up to the spoken position on return.
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active, ttsService?.state == .speaking,
                      let offset = ttsService?.currentOffsetUTF16 else { return }
                resetTTSFollowCursor()
                handleTTSOffsetChange(offset, spineHrefs: spineHrefs)
            }
            .onChange(of: ttsService?.currentOffsetUTF16) { _, newOffset in
                if let newOffset {
                    #if DEBUG
                    if ttsService?.state == .speaking {
                        ReaderRenderRecorder.readAloud("spoken", offset: newOffset)
                    }
                    #endif
                    handleTTSOffsetChange(newOffset, spineHrefs: spineHrefs)
                }
            }
    }
}
#endif
