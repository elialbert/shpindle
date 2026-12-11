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
//     → ReadiumTTSFollowSession (forward only from the start; throttle)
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

    /// Handles a TTS offset change: maps the flat offset → (href, fraction), asks
    /// the session whether to move, and if so drives the navigator via
    /// `navCommander`. No-op unless TTS is speaking and a mapper exists. The
    /// publication's reading-order hrefs resolve the OPF-relative spine href onto
    /// Readium's container-relative form (the WI-9a jump path's exact mapping).
    ///
    /// Task 0126: `ReadiumTTSFollowSession` moves forward only from where speech
    /// started, so starting read aloud never moves the reader, and records where
    /// reading started for the link-history Back pill once per session.
    func handleTTSOffsetChange(_ offset: Int, spineHrefs: [String]) {
        guard let tts = ttsService, tts.state == .speaking else { return }
        guard let mapper = ttsFollowMapper, !mapper.isEmpty else { return }
        guard let target = mapper.locate(offset: offset) else { return }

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
        var session = currentTTSFollowSession(for: tts)
        let action = session.decide(target, mapper: mapper, fractionThreshold: ttsFollowFractionThreshold)
        ttsFollowSession = session
        guard case .navigate(let recordBack) = action else { return }
        if recordBack, let origin = lastKnownReadiumLocator {
            navCommander.linkHistory.recordDeparture(from: origin)
        }
        // Review r2: `target.fraction` is a share of the chapter's TEXT, not a
        // rendered progression (images, headings, spacing). Navigate by the
        // spoken words themselves; the progression locator is only the fallback.
        let quote = mapper.sectionRange(forHref: target.href)
            .flatMap { tts.spokenQuote(at: offset, within: $0) }
        let spoken = quote.map { quote in
            readiumLocator.copy(text: {
                $0 = .init(after: quote.after, before: quote.before, highlight: quote.highlight)
            })
        }
        navCommander.followSpoken(spoken, fallback: readiumLocator)
        Self.ttsFollowLog.info(
            "follow nav: offset=\(offset, privacy: .public) → href=\(target.href, privacy: .public) frac=\(target.fraction, privacy: .public)"
        )
    }

    /// The follow session for the service's current reading session, starting a
    /// new one when the user started reading somewhere new.
    func currentTTSFollowSession(for tts: TTSService) -> ReadiumTTSFollowSession {
        if let session = ttsFollowSession, session.revision == tts.readingStartRevision { return session }
        return ReadiumTTSFollowSession(revision: tts.readingStartRevision, startOffset: tts.readingStartOffset)
    }

    /// Resume, return from background or remount: the next spoken offset
    /// catches the page up; the floor and Back flag are kept.
    func resyncTTSFollow() {
        ttsFollowSession?.resync()
    }

    /// The publication's reading-order hrefs (container-relative), parallel to
    /// the parser's `epubSpineHrefs`.
    var readingOrderHrefs: [String] {
        guard case .ready(let publication) = viewModel?.state else { return [] }
        return publication.readingOrder.map(\.href)
    }

    /// Task 0126: the OPF spine href for a Readium href, with the position
    /// broadcast's rules (exact / suffix / basename, then the verified-parallel
    /// reading-order index for duplicate basenames). Nil when unresolvable.
    func spineHref(forReadium locator: ReadiumShared.Locator) -> String? {
        ReadiumPositionBroadcast.spineResolved(
            currentVReaderLocator(from: locator),
            spineHrefs: epubSpineHrefs,
            readingOrderHrefs: readingOrderHrefs
        )?.href
    }

    /// Task 0126: where read aloud should start on the page on screen: the first
    /// text on the page, placed in its chapter by the relocate's progression.
    func readAloudStartAnchor() async -> TTSStartAnchor? {
        let visible = await navCommander.firstVisibleText?()
        guard let shown = lastKnownReadiumLocator, let href = spineHref(forReadium: shown) else {
            return nil
        }
        let progression = shown.locations.progression.flatMap { $0.isFinite ? $0 : nil }
        return TTSStartAnchor(
            href: href, progression: progression, quote: visible?.text, quoteBefore: visible?.before)
    }

    /// Task 0126: the anchor for Read on a selection: its chapter, position and
    /// quote (with the text before it to tell repeated phrases apart). An href
    /// that doesn't resolve is kept raw: the reader then falls back to the page
    /// on screen rather than speaking the selection's own offsets.
    func readAloudAnchor(for selection: Selection) -> TTSStartAnchor {
        TTSStartAnchor(
            href: spineHref(forReadium: selection.locator) ?? selection.locator.href.string,
            progression: selection.locator.locations.progression,
            quote: selection.locator.text.highlight,
            quoteBefore: selection.locator.text.before)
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
                resyncTTSFollow()
                await buildTTSFollowMapperIfNeeded()
                if let offset = ttsService?.currentOffsetUTF16 {
                    handleTTSOffsetChange(offset, spineHrefs: spineHrefs)
                }
            }
            .onChange(of: ttsService?.state) { _, newState in
                if newState == .speaking {
                    resyncTTSFollow()
                    Task { await buildTTSFollowMapperIfNeeded() }
                } else if newState == .idle || newState == nil {
                    ttsFollowSession = nil
                }
                // `.paused` keeps the session — resume continues following.
            }
            // Task 0126: a new start (Read aloud, or Read on a selection, possibly
            // while already speaking) follows on from the page now on screen.
            .onChange(of: ttsService?.readingStartRevision) { _, _ in
                if let tts = ttsService { ttsFollowSession = currentTTSFollowSession(for: tts) }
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
                resyncTTSFollow()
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
