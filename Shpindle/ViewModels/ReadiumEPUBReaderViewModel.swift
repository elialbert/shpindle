// Purpose: Feature #42 Phase 1 (WI-5) — @MainActor view model that opens an EPUB
// through the Readium 3.x opening flow (AssetRetriever → PublicationOpener with
// DefaultPublicationParser) off the main actor, then hands the resulting
// `Publication` back to the main actor so `ReadiumEPUBHost` can mount an
// `EPUBNavigatorViewController`. Holds the open lifecycle state (loading /
// ready / failed) the host renders, and the pure `epubPreferences()`
// translation to Readium `EPUBPreferences` (always paged — task 0001).
//
// Scope (WI-5): open + render + paginate. Scope (WI-6): reading-position save + restore — the pure Readium
// `Locator` ↔ `ShpindleLocator` envelope mapping pair, a debounced save driven
// by the coordinator's `locationDidChange`, and a restore that loads the saved
// envelope so the host can pass `initialLocation` into the navigator. Highlights,
// theme/font, search, and TTS land in later WIs (WI-7…WI-10).
//
// Concurrency (feature #42 round-1 Med-4): the open is `async` and runs off the
// main actor inside Readium's own executors; the `Publication` reference is
// handed back to this @MainActor VM. No WebKit/UIKit object is stored in a
// Sendable actor — the navigator itself is owned by the host's coordinator.
// The mapping functions are pure `nonisolated static` so they unit-test without
// a render; the debounced save reuses a `ReaderPositionService`-style task so
// rapid `locationDidChange` calls coalesce to one persist.
//
// @coordinates-with ReadiumEPUBHost.swift, EPUBLayoutPreference.swift,
//   ShpindleLocator.swift, PersistenceActor+ReadingPosition.swift

import Foundation
import OSLog
import ReadiumShared
import ReadiumStreamer
import ReadiumNavigator

@MainActor
@Observable
final class ReadiumEPUBReaderViewModel {

    /// Open lifecycle the host renders.
    enum OpenState {
        case loading
        case ready(Publication)
        case failed(String)
    }

    private(set) var state: OpenState = .loading

    private let fileURL: URL
    private let log = TailLogger(subsystem: "com.elialbert.shpindle", category: "ReadiumEPUB")

    /// High (Gate-4 round 2): set by `close()` to invalidate an in-flight
    /// `open()`. The host's `.onDisappear` calls `close()` while a suspended
    /// `open()` (inside the SwiftUI `.task`) may still resume and assign
    /// `.ready(publication)` after the close — re-leaking a fresh `Publication`
    /// past teardown. `open()` re-checks this after every `await` before
    /// mutating `state`, so a dismiss-during-open never installs a publication
    /// into a closed VM. `@MainActor`-isolated so the read/write is serialized.
    private var isClosed = false

    // MARK: - Position persistence (WI-6)

    private let fingerprint: DocumentFingerprint
    private let persistence: (any ShpindleLocatorPersisting)?
    private let deviceId: String
    private let positionSaveDebounceNs: UInt64
    /// The place last scheduled for saving or restored (task 0173: see `save`).
    private var lastSavedPlace: ReadiumShared.Locator?
    /// The place last written or restored: what `lastSavedPlace` goes back to
    /// when a write fails.
    private var persistedPlace: ReadiumShared.Locator?
    /// The last position write started (task 0181): each waits for the one before.
    private var lastWrite: Task<Void, Never>?
    private let positionSaveSleep: DebounceSleep

    /// Debounced save task — coalesces rapid `locationDidChange` calls so only
    /// the last reported locator persists (mirrors `ReaderPositionService`).
    private var saveTask: Task<Void, Never>?
    /// Monotonic version so a flush (`close()`) can drop a stale debounced write.
    private var saveVersion: UInt64 = 0
    /// The most recent Readium locator reported by the navigator, persisted on
    /// `close()` so a dismiss before the debounce fires still saves.
    private var pendingReadiumLocator: ReadiumShared.Locator?
    /// Task 0203: bumped whenever a place is reported or a write starts, so a
    /// failed write can tell whether anything newer came after it.
    private var placeGeneration: UInt64 = 0
    /// Task 0247: the book is visited from an Updates note: reported places are not saved
    /// (nor synced). The host sets it on open and on a visit's start, and clears it only when
    /// the visit becomes reading; a place still pending from before the visit is flushed as usual.
    var isVisiting = false

    /// WI-5 init kept for the render-only seam (and the existing WI-5 unit
    /// tests). Position persistence is inert when `persistence` is nil — the VM
    /// opens + renders but never saves/restores.
    init(fileURL: URL) {
        self.fileURL = fileURL
        self.fingerprint = ReadiumEPUBReaderViewModel.fingerprintPlaceholder
        self.persistence = nil
        self.deviceId = ""
        self.positionSaveDebounceNs = 2_000_000_000
        self.positionSaveSleep = DebounceSleeper.uptime
    }

    /// WI-6 init — wires reading-position save/restore through the injected
    /// persistence boundary. The host constructs this when it has a
    /// `modelContainer`.
    init(
        fileURL: URL,
        fingerprint: DocumentFingerprint,
        persistence: any ShpindleLocatorPersisting,
        deviceId: String,
        positionSaveDebounceNs: UInt64 = 2_000_000_000,
        positionSaveSleep: @escaping DebounceSleep = DebounceSleeper.uptime
    ) {
        self.fileURL = fileURL
        self.fingerprint = fingerprint
        self.persistence = persistence
        self.deviceId = deviceId
        self.positionSaveDebounceNs = positionSaveDebounceNs
        self.positionSaveSleep = positionSaveSleep
    }


    /// A throwaway fingerprint for the render-only WI-5 init; never persisted
    /// (the WI-5 init leaves `persistence` nil, so the mapping is never invoked).
    private static let fingerprintPlaceholder = DocumentFingerprint(
        contentSHA256: String(repeating: "0", count: 64),
        fileByteCount: 0,
        format: .epub
    )

    // MARK: - Opening

    /// Opens the EPUB via Readium's `AssetRetriever` → `PublicationOpener`.
    /// Idempotent: a second call after a successful open is a no-op so a
    /// transient host re-mount does not reopen. The heavy parse runs inside
    /// Readium's async executors (off the main actor); the `Publication` is
    /// stored back on this @MainActor VM after the host prepares its overlays.
    func open(prepareForDisplay: (@MainActor (ReadiumShared.Publication) async -> Void)? = nil) async {
        if case .ready = state { return }
        guard !isClosed else { return }

        guard let assetURL = FileURL(url: fileURL) else {
            state = .failed("invalid file URL")
            log.error("ReadiumEPUB open: invalid FileURL")
            return
        }

        let assetRetriever = AssetRetriever(
            formatSniffer: DefaultFormatSniffer(),
            resourceFactory: FileResourceFactory(),
            archiveOpener: DefaultArchiveOpener()
        )
        let opener = PublicationOpener(parser: DefaultPublicationParser())

        switch await assetRetriever.retrieve(url: assetURL) {
        case let .failure(error):
            guard !isClosed else { return }
            state = .failed(String(describing: error))
            log.error("ReadiumEPUB retrieve failed: \(String(describing: error), privacy: .public)")
        case let .success(asset):
            switch await opener.open(asset: asset, allowUserInteraction: false) {
            case let .failure(error):
                guard !isClosed else { return }
                state = .failed(String(describing: error))
                log.error("ReadiumEPUB open failed: \(String(describing: error), privacy: .public)")
            case let .success(publication):
                // High (Gate-4 round 2): the host disappeared mid-open — do
                // NOT install the freshly-opened publication into a closed VM.
                guard !isClosed else { return }
                ReaderOpenTrace.mark("publication")
                await prepareForDisplay?(publication)
                guard !isClosed else { return }
                state = .ready(publication)
                #if DEBUG
                LiveReaderObjects.track(self, as: "epubViewModel")
                LiveReaderObjects.track(publication, as: "epubPublication")
                #endif
                log.info("ReadiumEPUB opened: \(publication.metadata.title ?? "untitled", privacy: .private)")
                // Task 0247: a visit from an Updates note does not move the book up the
                // recently-opened order; it does once the visit becomes reading.
                if !isVisiting { await updateLastOpened() }
            }
        }
    }

    // MARK: - Teardown

    /// Releases the open `Publication` (dropping Readium's container + the
    /// EPUB's open file handles) and returns to the loading state. Called from
    /// the host's `.onDisappear` when the reader genuinely leaves the hierarchy
    /// (nav pop) so the publication is freed deterministically rather than
    /// waiting on `@State` teardown timing — the bug-#252 lesson applied to the
    /// Readium engine: tie the close to the resource owner (the host). The
    /// navigator/registry side of teardown is handled by the representable's
    /// `dismantleUIViewController`. Idempotent. Sets `isClosed` first so an
    /// in-flight `open()` that resumes after this point cannot re-install a
    /// publication (Gate-4 round-2 High).
    func close() {
        isClosed = true
        state = .loading
        // Synchronous close() is the WI-5 render-only test seam — `persistence`
        // is nil there, so nothing is ever pending. Just cancel the timer. The
        // host uses the awaitable `closeAndFlush()` so the final position is
        // guaranteed to persist before suspension.
        saveVersion &+= 1
        saveTask?.cancel()
        saveTask = nil
        pendingReadiumLocator = nil
    }

    /// Awaitable teardown for the host's `.onDisappear`: resets state, flushes a
    /// still-pending debounced save, AND awaits any in-flight persist, so the
    /// final position is guaranteed written before iOS suspends the app (the
    /// host wraps this in `beginBackgroundTask`). Mirrors `EPUBReaderViewModel`.
    ///
    /// Gate-4 round-1 High: the debounce task can already have consumed the
    /// pending locator and be mid-`persist` when teardown fires. Cancelling the
    /// task only stops its `Task.sleep`, not an already-running DB write — so we
    /// both flush a still-pending locator AND `await` the in-flight task's value.
    /// Exactly one of the two paths fires (pending is nil once the task consumes
    /// it), so there is no double-persist; all state is `@MainActor`-serialized.
    func closeAndFlush() async {
        isClosed = true
        state = .loading
        saveVersion &+= 1
        let inFlight = saveTask
        saveTask?.cancel()
        saveTask = nil
        let pending = pendingReadiumLocator
        pendingReadiumLocator = nil
        if let pending {
            // The debounce hadn't fired yet (locator still pending) — persist now.
            await persist(pending)
        }
        // Await a persist the debounce task already started before we cancelled.
        await inFlight?.value
        // Task 0203: a write queued by an earlier flush (a background retry)
        // may still be running; close must not return before it finishes.
        await lastWrite?.value
        // Task 0203 (PR review): a write that failed while close was waiting
        // restored its place to pending (only when nothing newer exists), and
        // nothing flushes after close. Write it once more, awaited: bounded,
        // no loop. A second failure is dropped (the store is failing).
        if let retry = pendingReadiumLocator {
            pendingReadiumLocator = nil
            await persist(retry)
            pendingReadiumLocator = nil
        }
        NotificationCenter.default.post(name: .readerDidClose, object: fingerprint.canonicalKey)
    }

    /// Flushes the reading position before suspension.
    func onBackground() async {
        // Codex round-2 High: mirror `closeAndFlush()`'s in-flight handling —
        // the debounce task may have already consumed the pending locator and
        // be mid-`persist`; cancelling only stops its sleep, so flush any
        // still-pending locator AND await the in-flight write before letting
        // the host end its background task.
        let inFlight = saveTask
        saveVersion &+= 1
        saveTask?.cancel()
        saveTask = nil
        let pending = pendingReadiumLocator
        pendingReadiumLocator = nil
        if let pending { await persist(pending) }
        await inFlight?.value
        await lastWrite?.value
    }

    /// Test seam (task 0203): whether a reported place still waits for a flush.
    var isClosedForTests: Bool { isClosed }
    var hasPendingPlace: Bool { pendingReadiumLocator != nil }


    /// Surface an `EPUBNavigatorViewController` init failure (thrown from the
    /// representable's `makeUIViewController`) into the host's render state so
    /// the host swaps in its `.failed` error view instead of leaving an empty
    /// placeholder controller on screen.
    func markNavigatorInitFailed(_ message: String) {
        state = .failed(message)
    }

    // MARK: - Preferences mapping (pure)

    /// WI-5 default entry point, kept as a thin wrapper over the WI-7 full
    /// mapping (default theme + typography). EPUB is paged-only (task 0001), so
    /// the result is always horizontal paginated (`scroll: false`). Prefer
    /// `epubPreferences(theme:typography:calibratedFontSizePt:)` (in +Mapping)
    /// for the full theme/font mapping the host submits. Pure + static so the
    /// mapping is unit-testable without a render.
    nonisolated static func epubPreferences() -> EPUBPreferences {
        // Default typography is 18pt = `fontSizeBasePt`, so the calibrated EPUB
        // size of the default is the base itself → a 1.0 multiplier. (Callers
        // wanting the calibrated production value use the full overload + the
        // host's `calibrator`.)
        epubPreferences(
            theme: .default,
            typography: TypographySettings(),
            calibratedFontSizePt: fontSizeBasePt
        )
    }

    // MARK: - Position save / restore (WI-6)

    /// Schedules a debounced position save from the coordinator's
    /// `locationDidChange`. Rapid calls coalesce — only the last locator
    /// persists after `positionSaveDebounceNs`. Inert when persistence is nil
    /// (render-only WI-5 init) or the VM is closed.
    func save(readiumLocator: ReadiumShared.Locator) {
        guard persistence != nil, !isClosed, !isVisiting else { return }
        // Task 0173: the same chapter and content anchor as the place last
        // saved (or restored) is a relayout of it (fonts, a line fit, a
        // rotation), not the reader moving: not saved, so not synced either.
        if let lastSavedPlace, Self.isSamePlace(readiumLocator, lastSavedPlace) {
            // Task 0181: back at the place last saved while the failed write
            // of another place is still pending: the reader left that place,
            // so a later flush must not write it.
            if let pending = pendingReadiumLocator, !Self.isSamePlace(pending, lastSavedPlace) {
                pendingReadiumLocator = nil
            }
            return
        }
        lastSavedPlace = readiumLocator
        pendingReadiumLocator = readiumLocator
        placeGeneration &+= 1

        saveVersion &+= 1
        let capturedVersion = saveVersion
        let debounce = Duration.nanoseconds(clamping: positionSaveDebounceNs)
        let sleep = positionSaveSleep
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await sleep(debounce)
            guard !Task.isCancelled, let self, self.saveVersion == capturedVersion else { return }
            let loc = self.pendingReadiumLocator
            self.pendingReadiumLocator = nil
            if let loc { await self.persist(loc) }
        }
    }

    /// Task 0181: the place the host restores is already saved. Its first
    /// report (the restore delivering it, in whatever layout the reopen has)
    /// is then a relayout of it and writes nothing, so it neither bumps the
    /// saved position's time nor queues a sync. Only before the first save.
    func noteRestoredPlace(_ locator: ReadiumShared.Locator) {
        guard lastSavedPlace == nil else { return }
        lastSavedPlace = locator
        persistedPlace = locator
    }

    /// Task 0247: the visit became reading: places save from now on, and the book counts as
    /// opened now (an open while visiting left its last-opened date alone).
    func visitBecameReading() {
        guard isVisiting else { return }
        isVisiting = false
        if case .ready = state { Task { await updateLastOpened() } }
    }

    private func updateLastOpened() async {
        if let positionStore = persistence as? any ReadingPositionPersisting {
            try? await positionStore.updateLastOpened(bookFingerprintKey: fingerprint.canonicalKey, date: Date())
        }
    }

    /// Task 0247: the place saved on disk (or being written), for the visit's trace lines.
    var savedPlace: ReadiumShared.Locator? { lastSavedPlace ?? persistedPlace }

    /// Loads the saved position and maps it back to a Readium `Locator` for the
    /// host to pass as the navigator's `initialLocation`. Returns nil when there
    /// is nothing to restore (no persistence, no saved envelope, non-Readium
    /// envelope, or a decode failure).
    func restoredReadiumLocator() async -> ReadiumShared.Locator? {
        guard let persistence else { return nil }
        let envelope = try? await persistence.loadShpindleLocator(
            bookFingerprintKey: fingerprint.canonicalKey
        )
        guard let envelope else { return nil }
        let locator = ReadiumEPUBReaderViewModel.readiumLocator(from: envelope)
        if let locator { noteRestoredPlace(locator) }
        return locator
    }

    /// Awaitable envelope dual-write. Maps the Readium locator → envelope +
    /// legacy `Locator` and saves both in one transaction. Persistence errors
    /// are non-fatal (logged) — a failed position save degrades gracefully.
    private func persist(_ readiumLocator: ReadiumShared.Locator) async {
        // Task 0181 (PR #202 review): the place a write carries is the newest
        // one heading for the store, a retry of a failed place included, so
        // the relayout check compares later reports with it: coming back to
        // the place written before is then a move, saved after this write.
        lastSavedPlace = readiumLocator
        placeGeneration &+= 1
        let generation = placeGeneration
        // Writes reach the store in the order they start, so the newest
        // place is the one left on disk.
        let previous = lastWrite
        let write = Task { @MainActor [weak self] in
            await previous?.value
            await self?.write(readiumLocator, generation: generation)
        }
        lastWrite = write
        await write.value
    }

    private func write(_ readiumLocator: ReadiumShared.Locator, generation: UInt64) async {
        guard let persistence else { return }
        let trace = ReaderPerformance(.positionSave)
        var saved = false
        defer { trace.finish(completed: saved) }
        guard let envelope = ReadiumEPUBReaderViewModel.makeShpindleLocator(
            from: readiumLocator,
            fingerprintKey: fingerprint.canonicalKey,
            fingerprint: fingerprint,
            originalFormat: fingerprint.format
        ), let legacy = envelope.legacyLocator else {
            log.error("ReadiumEPUB position save: failed to map locator")
            return
        }
        trace.mark("mapped")
        do {
            try await persistence.saveShpindleLocator(
                bookFingerprintKey: fingerprint.canonicalKey,
                shpindleLocator: envelope,
                legacyLocator: legacy,
                deviceId: deviceId
            )
            saved = true
            persistedPlace = readiumLocator
        } catch {
            log.error(
                "ReadiumEPUB position save failed: \(String(describing: error), privacy: .public)"
            )
            // Task 0173: not written, so not "saved" for the relayout check:
            // the next report of this place saves again, and it stays pending
            // for the next flush unless a newer one is.
            // Task 0181: only if it is still the place last reported: a newer
            // one reported while this write was in flight stays the one to
            // compare with.
            // Task 0203: and only if nothing newer was reported or queued
            // since this write started (a newer write of the same place
            // would otherwise be forgotten as "saved").
            if placeGeneration == generation, let lastSavedPlace, Self.isSamePlace(lastSavedPlace, readiumLocator) {
                self.lastSavedPlace = persistedPlace
            }
            // Task 0203: and only if nothing newer was reported or queued
            // since this write started; a newer write may already have
            // consumed the pending place, and this one would then be restored
            // over it.
            if pendingReadiumLocator == nil, placeGeneration == generation {
                pendingReadiumLocator = readiumLocator
            }
        }
    }
}
