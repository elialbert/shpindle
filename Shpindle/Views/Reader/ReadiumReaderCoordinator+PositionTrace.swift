// Purpose: Task 0242 — the EPUB reader's side of `PositionTrace`: snapshot lines on
// open/restore, foreground, background, terminate and close, and one `turn` line per
// relocation with the source the producers left (see PositionTrace.swift for formats).
//
// Key decisions:
// - The relocation hook does no JS: it takes the source, snapshots the numbers, and
//   schedules the top-words read for after the page has settled (`settleDelay`), with a
//   50 ms limit through `evaluateWithoutNoting` (never counts as an unanswered script).
// - A relocation before the last one settled flushes that one with `top="-"`.
// - Relocations during a restore or relayout are not turns: the open/restore line covers them.
// - Close, background and terminate use the cached words of the last settled page and the
//   position last passed on to be saved (`lastDeliveredLocation`): no JS while leaving.
// - Lifecycle notifications go through `addMainActorObserver` (main-actor, never blocks a poster).
//
// @coordinates-with: PositionTrace.swift, ReadiumReaderCoordinator.swift (attach, detach,
//   locationDidChange), ReadiumReaderCoordinator+Restore.swift (revealPage),
//   ReadiumEPUBHost+Navigation.swift (turn and jump producers)

#if canImport(UIKit)
import Foundation
import ReadiumNavigator
import ReadiumShared
import UIKit

/// What the coordinator remembers between trace lines.
struct PositionTraceState {
    /// Where the last relocation put the reader, with its words once settled.
    var shown: PositionTrace.Spot?
    var pending: Pending?
    var settle: Task<Void, Never>?
    var observers: [NSObjectProtocol] = []
    /// The place a reopen was asked to restore, until the reveal line has said it.
    var restoring: ReadiumShared.Locator?
    var wasBackgrounded = false
    /// Changes with every `positionTraceBegin`/close: a task from an earlier session must not write.
    var session = UUID()
    /// Open/restore/foreground snapshots waiting for the page to land, by id.
    var landings: [UUID: Landing] = [:]
    var landingTasks: [UUID: Task<Void, Never>] = [:]
    /// The last location Readium reported, restore and relayout included: where the page is.
    var reported: ReadiumShared.Locator?
    /// Between `attach` and `detach`: a reveal during teardown says nothing.
    var isActive = false
    /// Tests: stands in for the page's words, and shortens the wait for the page to settle.
    var wordsOverride: (@MainActor () async -> String?)?
    var settleDelay: Duration = .milliseconds(600)

    /// Where a reveal or foreground put the reader. The location follows Readium's report of
    /// the landing until the first input; after that the words are not trusted.
    struct Landing {
        let event: String
        let saved: ReadiumShared.Locator?
        var location: ReadiumShared.Locator?
        let inputs: Int
    }

    struct Pending {
        let source: PositionTrace.Source
        let from: PositionTrace.Spot?
        var to: PositionTrace.Spot
        let app: String
        /// `PositionTrace.inputCount` when the turn arrived.
        var inputs = 0
    }
}

extension ReadiumReaderCoordinator {
    func positionSpot(of locator: ReadiumShared.Locator?, top: String? = nil) -> PositionTrace.Spot {
        PositionTrace.Spot(
            href: locator?.href.string,
            progression: locator?.locations.progression,
            totalProgression: locator?.locations.totalProgression,
            position: locator?.locations.position,
            top: top)
    }

    // MARK: Lifecycle

    func positionTraceBegin(restoring: ReadiumShared.Locator?) {
        positionTraceEndObserving()
        positionTrace.landingTasks.values.forEach { $0.cancel() }
        positionTrace = PositionTraceState()
        positionTrace.isActive = true
        positionTrace.restoring = restoring
        let center = NotificationCenter.default
        positionTrace.observers = [
            center.addMainActorObserver(forName: UIApplication.didEnterBackgroundNotification) { [weak self] in
                guard let self else { return }
                positionTrace.wasBackgrounded = true
                positionTraceLeaving("background")
            },
            center.addMainActorObserver(forName: Notification.Name("ShpindleReadiumSelectionDragTurn")) {
                PositionTrace.noteIntent(.selectionDrag)
            },
            center.addMainActorObserver(forName: UIApplication.willTerminateNotification) { [weak self] in
                self?.positionTraceLeaving("terminate")
            },
            center.addMainActorObserver(forName: UIApplication.didBecomeActiveNotification) { [weak self] in
                self?.positionTraceForeground()
            },
        ]
    }

    private func positionTraceEndObserving() {
        positionTrace.observers.forEach(NotificationCenter.default.removeObserver)
        positionTrace.observers = []
    }

    func positionTraceClose() {
        positionTraceFlushPending()
        positionTraceFlushLandings()
        positionTraceLeaving("close")
        positionTrace.settle?.cancel()
        positionTrace.landingTasks.values.forEach { $0.cancel() }
        positionTraceEndObserving()
        positionTrace = PositionTraceState()
    }

    /// The saved position (what was last passed on) and the words last seen for it.
    private func positionTraceLeaving(_ event: String) {
        guard let saved = lastDeliveredLocation ?? boundNavigator?.currentLocation else { return }
        var spot = positionSpot(of: saved)
        if let shown = positionTrace.shown, shown.progression == spot.progression, shown.href == spot.href {
            spot.top = shown.top
        }
        PositionTrace.emit(PositionTrace.snapshotLine(event: event, book: fingerprintKey, spot: spot))
    }

    /// Back in the foreground: where the reader is now, with its words.
    private func positionTraceForeground() {
        guard positionTrace.isActive, positionTrace.wasBackgrounded, !isPageCovered,
              restoreTarget == nil else { return }
        positionTrace.wasBackgrounded = false
        positionTraceLand(event: "foreground", saved: nil)
    }

    /// The page is uncovered: where the open or restore landed.
    func positionTraceRevealed() {
        guard positionTrace.isActive else { return }
        let saved = positionTrace.restoring
        positionTrace.restoring = nil
        positionTraceLand(event: saved == nil ? "open" : "restore", saved: saved)
    }

    /// Takes the landing now, lets Readium's report of it arrive (it comes a beat after the
    /// reveal), then reads the words, unless an input came first.
    private func positionTraceLand(event: String, saved: ReadiumShared.Locator?) {
        let id = UUID()
        let session = positionTrace.session
        positionTrace.landings[id] = .init(
            event: event, saved: saved,
            location: positionTrace.reported ?? boundNavigator?.currentLocation ?? lastDeliveredLocation,
            inputs: PositionTrace.inputCount)
        positionTrace.landingTasks[id] = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: positionTrace.settleDelay)
            guard !Task.isCancelled, positionTrace.session == session, positionTrace.isActive,
                  let landing = positionTrace.landings[id] else { return }
            let words = landing.inputs == PositionTrace.inputCount ? await positionTraceWords() : nil
            // The probe awaited: the reader may have closed or reopened meanwhile.
            guard !Task.isCancelled, positionTrace.session == session, positionTrace.isActive,
                  let landed = positionTrace.landings[id] else { return }
            let trusted = landed.inputs == PositionTrace.inputCount
            positionTraceEmit(landed, id: id, top: trusted ? words : "-")
        }
    }

    private func positionTraceEmit(_ landing: PositionTraceState.Landing, id: UUID, top: String?) {
        positionTrace.landings[id] = nil
        positionTrace.landingTasks[id] = nil
        let spot = positionSpot(of: landing.location, top: top)
        // A turn that settled meanwhile is the newer truth.
        if positionTrace.pending == nil, positionTrace.shown == nil || landing.inputs == PositionTrace.inputCount {
            positionTrace.shown = spot
        }
        PositionTrace.emit(PositionTrace.snapshotLine(
            event: landing.event, book: fingerprintKey, spot: spot,
            saved: landing.saved.map { positionSpot(of: $0) }))
    }

    /// Closing: landings still waiting are written now, words unknown.
    private func positionTraceFlushLandings() {
        for (id, landing) in positionTrace.landings { positionTraceEmit(landing, id: id, top: "-") }
    }

    /// The words at the top of the page now, or nil (no page, or the probe ran over its limit).
    func positionTraceWords() async -> String? {
        if let override = positionTrace.wordsOverride { return PositionTrace.words(await override()) }
        guard let navigator = boundNavigator else { return nil }
        return await positionTraceTopWords(in: navigator)
    }

    func positionTraceTopWords(in navigator: EPUBNavigatorViewController) async -> String? {
        guard case let .success(value)? = await evaluateWithoutNoting(
            ReaderFirstVisibleText.script, in: navigator, limit: PositionTrace.probeLimitNanoseconds),
              let text = value as? String else { return nil }
        return PositionTrace.words(text)
    }

    // MARK: Turns

    /// Readium reported a location. Cheap: no JS here.
    func positionTraceRelocated(_ locator: ReadiumShared.Locator) {
        positionTrace.reported = locator
        for (id, landing) in positionTrace.landings where landing.inputs == PositionTrace.inputCount {
            positionTrace.landings[id]?.location = locator
        }
        guard restoreTarget == nil, !isRelayoutRestore, hasRevealedPage else { return }
        let to = positionSpot(of: locator)
        let from = positionTrace.pending?.to ?? positionTrace.shown
        // Same place again (Readium re-reports on relayout and reload): not a turn.
        guard from == nil || from?.href != to.href || from?.progression != to.progression else { return }
        positionTraceFlushPending()
        let source = PositionTrace.takeSource()
        var previous = from
        previous?.top = positionTrace.shown?.href == from?.href && positionTrace.shown?.progression == from?.progression
            ? positionTrace.shown?.top : nil
        positionTrace.pending = .init(source: source, from: previous, to: to, app: PositionTrace.appState(),
                                         inputs: PositionTrace.inputCount)
        positionTrace.settle?.cancel()
        let session = positionTrace.session
        positionTrace.settle = Task { @MainActor [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: positionTrace.settleDelay)
            guard !Task.isCancelled, positionTrace.session == session, positionTrace.isActive else { return }
            let top = await positionTraceWords()
            guard !Task.isCancelled, positionTrace.session == session, positionTrace.isActive,
                  positionTrace.pending != nil else { return }
            // Another input since this turn: the page may be moving again, so say so.
            let moved = positionTrace.pending?.inputs != PositionTrace.inputCount
            positionTrace.pending?.to.top = moved ? "-" : top
            positionTraceFlushPending(settled: true)
        }
    }

    /// Writes the pending turn line. Unsettled (`top="-"`) when the next turn came first.
    private func positionTraceFlushPending(settled: Bool = false) {
        guard let pending = positionTrace.pending else { return }
        positionTrace.pending = nil
        positionTrace.settle?.cancel()
        positionTrace.shown = pending.to
        // Same words under an unnamed source is relayout drift, not a turn.
        // An unnamed move with nothing before it is the book settling after open.
        if case .unknown = pending.source, pending.from == nil { return }
        if case .unknown = pending.source, let a = pending.to.top, a != "?", a != "-",
           a == pending.from?.top { return }
        PositionTrace.emit(PositionTrace.turnLine(
            source: pending.source, book: fingerprintKey, from: pending.from, to: pending.to,
            settled: settled, app: pending.app))
    }
}
#endif
