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
//     → TTSService.followSpan (the spoken sentence, task 0133)
//     → navCommander.readAloud.place (where it is relative to the page on screen)
//     → underline it; ReadAloudFollowStep: stay while the spoken word is on the
//       page, goForward when it is on the next page, a locator jump only to
//       catch up. Never backwards. Starting read aloud never moves the page.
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
// resets the offset to 0, which the `.speaking` guard ignores). Stop clears the
// underline and leaves the page alone (task 0133). The observers are torn down
// with the host body.
//
// SwiftUI `@State` cannot live in an extension, so the stored follow state lives
// on `ReadiumEPUBHost` (in `ReadiumEPUBHost.swift`); this file owns the build +
// follow methods + the observers modifier.
//
// @coordinates-with: ReadiumEPUBHost.swift, ReadiumTTSFollowMapper.swift,
//   ReadiumReaderCoordinator+ReadAloudFollow.swift (task 0133: place, underline, turn),
//   ReadiumEPUBReaderViewModel+Navigation.swift, ReadiumNavCommander (in
//   ReadiumEPUBHost+Navigation.swift), ReaderTTSTextLoader.swift,
//   EPUBTextExtractor.swift, TTSService.swift

#if canImport(UIKit)
import SwiftUI
import ReadiumShared
import ReadiumNavigator
import OSLog

extension ReadiumEPUBHost {

    private static let ttsFollowLog = TailLogger(
        subsystem: "com.elialbert.shpindle", category: "ReadiumTTSFollow"
    )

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

    /// Handles a TTS offset change: queues a follow-along step
    /// (`ReadAloudFollowState.step`). Offsets arriving while one is handled are
    /// coalesced: only the latest is handled next.
    func handleTTSOffsetChange(_ offset: Int, spineHrefs: [String]) {
        guard let tts = ttsService, tts.state == .speaking else { return }
        guard let mapper = ttsFollowMapper, !mapper.isEmpty, let page = navCommander.readAloud else { return }
        let history = navCommander.linkHistory
        let context = ReadAloudFollowContext(
            tts: tts, mapper: mapper, page: page,
            lastKnown: { lastKnownReadiumLocator },
            chapterOf: { spineHref(forReadium: $0) },
            order: { [spine = epubSpineHrefs] in spine.firstIndex(of: $0) },
            recordBack: { history.recordDeparture(from: $0) },
            otherChapter: { offset, target in
                spokenLocators(offset, target: target, tts: tts, mapper: mapper, spineHrefs: spineHrefs)
            })
        ttsFollow.enqueue(offset, context)
    }

    /// The spoken words in another chapter as a quote locator, with the
    /// chapter's text-share progression as the fallback.
    private func spokenLocators(
        _ offset: Int, target: ReadiumTTSFollowMapper.Target, tts: TTSService,
        mapper: ReadiumTTSFollowMapper, spineHrefs: [String]
    ) -> (ReadiumShared.Locator?, ReadiumShared.Locator?) {
        let vLocator = Locator(
            bookFingerprint: fingerprint,
            href: target.href,
            progression: target.fraction,
            totalProgression: nil, cfi: nil, page: nil,
            charOffsetUTF16: nil, charRangeStartUTF16: nil, charRangeEndUTF16: nil,
            textQuote: nil, textContextBefore: nil, textContextAfter: nil
        )
        let fallback = ReadiumEPUBReaderViewModel.readiumLocator(fromShpindle: vLocator, spineHrefs: spineHrefs)
        let quote = mapper.sectionRange(forHref: target.href)
            .flatMap { tts.spokenQuote(at: offset, within: $0) }
        guard let fallback, let quote else { return (nil, fallback) }
        let spoken = fallback.copy(text: {
            $0 = .init(after: quote.after, before: quote.before, highlight: quote.highlight)
        })
        return (spoken, fallback)
    }

    /// Resume, return from background or remount: the next spoken offset
    /// catches the page up (the follow-along handles any distance forward).
    func resyncTTSFollow() {
        ttsFollow.resync()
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
            currentShpindleLocator(from: locator),
            spineHrefs: epubSpineHrefs,
            readingOrderHrefs: readingOrderHrefs
        )?.href
    }

    /// Task 0126: where read aloud should start on the page on screen: the first
    /// text on the page, placed in its chapter by the relocate's progression.
    func readAloudStartAnchor() async -> TTSStartAnchor? {
        let visible = await navCommander.firstVisibleText?()
        #if DEBUG
        // Task 0214: a gate run read aloud from offset 0 with the page's first words
        // found. Which chapter the location names and which the words came from, so
        // the next failure says whether the location lagged the page.
        ReaderRenderRecorder.readAloudCheck(
            "startAnchor", source: lastKnownReadiumLocator.flatMap { spineHref(forReadium: $0) } ?? "none",
            passed: lastKnownReadiumLocator.map { shown in
                visible?.resource.map { ReadiumReaderCoordinator.sameResource($0, shown.href.string) } ?? true
            } ?? false,
            detail: "location=\(lastKnownReadiumLocator?.href.string ?? "nil") "
                + "p=\(lastKnownReadiumLocator?.locations.progression.map { String($0) } ?? "nil") "
                + "text=\(visible?.resource ?? "nil")")
        #endif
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
                    // Task 0133: Stop leaves the page where reading reached; only
                    // the underline goes.
                    ttsFollow.end()
                    navCommander.readAloud?.underline(nil, nil)
                }
                // `.paused` keeps the underline; resume continues following.
            }
            // Task 0126: a new start (Read aloud, or Read on a selection, possibly
            // while already speaking) follows on from the page now on screen.
            .onChange(of: ttsService?.readingStartRevision) { _, _ in
                if let tts = ttsService, ttsFollow.begin(revision: tts.readingStartRevision) {
                    // A new start: the last session's underline goes.
                    navCommander.readAloud?.underline(nil, nil)
                }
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
            // Review r2: an underline left in another chapter goes when the
            // chapter on screen changes, even while paused.
            .onChange(of: lastKnownReadiumLocator?.href.string) { _, href in
                ttsFollow.chapterShown(href, page: navCommander.readAloud)
            }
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
