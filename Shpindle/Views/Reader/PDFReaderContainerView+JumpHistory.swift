// Purpose: Task 0159 — Back/Forward history for the PDF reader, the same model
// as EPUB (`ReaderJumpHistory`) over page indexes. Search results, highlights,
// notes, bookmarks, contents, Go to page and the scrubber all record; page
// turns and scrolling do not. Saved per book like the EPUB history.
//
// @coordinates-with: ReaderJumpHistory.swift, PDFReaderContainerView.swift,
//   PDFReaderContainerView+Overlays.swift

import Foundation
import Observation

/// Task 0160: what a PDF open reads before the reader is placed: the book's
/// saved history and its saved position with that position's provenance.
/// One read, used for both the page shown and the history.
struct PDFOpening: Sendable, Equatable {
    var record: ReaderJumpHistoryRecord?
    var position = PersistenceActor.SavedPositionSnapshot()
}

/// Task 0160: jumps made before a book's history was installed (its saved
/// place still loading). Plain values, so they can be merged off the reader.
struct PDFEarlyJumps: Sendable, Equatable {
    var back: [Int] = []
    var forward: [Int] = []
    /// The first jump made before the opening place was known: it leaves from that place.
    var openingTarget: Int?
    /// Where those jumps left the reader.
    var location: Int?

    var isEmpty: Bool { back.isEmpty && forward.isEmpty && openingTarget == nil }

    /// `restored` (the saved stacks) with these jumps on top. If the reader
    /// moved before the opening place was known, that place goes on Back
    /// first, so it can still be returned to.
    func merged(onto restored: ReaderJumpHistory<Int>, openingAt page: Int?, readerMoved: Bool) -> ReaderJumpHistory<Int> {
        var history = restored
        if let page, openingTarget != nil || readerMoved, page != (openingTarget ?? location) {
            history.recordJump(from: page)
        }
        if !back.isEmpty || !forward.isEmpty {
            back.forEach { history.recordJump(from: $0) }
            history = ReaderJumpHistory(back: history.back, forward: forward)
        }
        return history
    }
}

@MainActor @Observable
final class PDFJumpHistory: ReaderHistoryNavigating {
    private(set) var history = ReaderJumpHistory<Int>() {
        didSet { persister?.historyChanged(history) }
    }
    @ObservationIgnored private var persister: ReaderJumpHistoryPersister<Int>?
    /// Bumped when an open starts and when the reader closes: an open installs
    /// only if no bump happened in between (a closed reader never installs).
    @ObservationIgnored private var session = 0
    /// Task 0160 review: installed once, closed once. A closed history never
    /// saves again, and jumps are saved as early ones only if never installed.
    @ObservationIgnored private var installed = false
    @ObservationIgnored private var closed = false
    /// The open in flight: its book, store and the load of its `PDFOpening`.
    @ObservationIgnored private var opening: (key: String, store: ReaderJumpHistoryStore, load: Task<PDFOpening, Never>)?
    /// A jump made before the reader was anywhere known leaves from the
    /// opening place; its target is held until that place is known.
    @ObservationIgnored private var openingJumpTarget: Int?
    /// Where the reader is before install, once anything moved them (a jump,
    /// Back/Forward, a link, scrolling). Later early jumps leave from here.
    @ObservationIgnored private var earlyLocation: Int?
    /// Task 0160: every navigation the reader made (jump, Back/Forward, page
    /// turn, followed link). An open never moves a reader who navigated.
    @ObservationIgnored private(set) var navigations = 0
    /// Task 0247: the book is visited from an Updates note: nothing is written (installed history,
    /// early jumps, the place) until the visit becomes reading, when the stacks and place are
    /// written as they are then. A close or background meanwhile leaves the saved history as it was.
    @ObservationIgnored var isPaused = false {
        didSet {
            persister?.isPaused = isPaused
            if oldValue, !isPaused { _ = flush() }
        }
    }

    /// Task 0160: saves of jumps made before install, per book. A later open
    /// of the book reads its history only after they land. Task 0165: and
    /// after the closed reader's position save.
    private static var pendingSaves: [String: Task<Void, Never>] = [:]

    var canGoBack: Bool { !history.back.isEmpty }
    var canGoForward: Bool { !history.forward.isEmpty }

    /// True once this open's history is installed: the reader's page is then
    /// a real place to leave from.
    var isOpeningKnown: Bool { installed && !closed }

    /// The open in flight, if any.
    var openingLoad: Task<PDFOpening, Never>? { opening?.load }

    /// Starts an open of `key`: `load` reads its `PDFOpening` once, after any
    /// earlier session's unsaved jumps have landed.
    @discardableResult
    func beginSession(
        key: String, store: ReaderJumpHistoryStore = .shared,
        load: @escaping @Sendable () async -> PDFOpening
    ) -> Int {
        session += 1
        let prior = Self.pendingSaves[key]
        opening = (key, store, Task {
            await prior?.value
            return await load()
        })
        return session
    }

    /// The current session, for `install`.
    var currentSession: Int { session }

    /// Ends the session (the reader closed), saving first. Jumps made before
    /// install are saved once the opening place is known; the returned task
    /// resolves when that save is queued. Task 0165: `savingPosition` (the
    /// reader's own position save) joins the book's reopen barrier, so a
    /// reopen reads the saved place only after it lands too.
    @discardableResult
    func endSession(savingPosition: (@MainActor () async -> Void)? = nil) -> Task<Void, Never>? {
        let pending = flush()
        closed = true
        session += 1
        persister = nil
        guard let savingPosition else { return pending }
        let position = Task { await savingPosition() }
        guard let key = opening?.key else { return position }
        // After `flush`: the early save, or an earlier session's save still in flight.
        let prior = Self.pendingSaves[key]
        let saved = Task {
            await prior?.value
            await position.value
        }
        Self.registerPendingSave(saved, key: key)
        return saved
    }

    /// Installs a book's saved history; from then on every change is saved.
    /// `openingAt` is the saved page (read with `openedFromSync`, one row);
    /// `location` is where the reader is now (`last`). Jumps made before are
    /// kept on top of the saved stacks; one made before the opening place was
    /// known leaves from `openingAt`, and so does a reader who moved
    /// (`readerMoved`) before it was known. Skipped if `session` is stale.
    func install(
        _ record: ReaderJumpHistoryRecord?, key: String, openingAt page: Int?, openedFromSync: Bool,
        location: Int? = nil, readerMoved: Bool = false, session: Int? = nil,
        store: ReaderJumpHistoryStore = .shared
    ) {
        if closed { return }
        if let session, session != self.session { return }
        let early = earlyJumps
        persister = nil
        let restored = ReaderJumpHistoryPersister<Int>.restored(
            record, openingAt: page, openedFromSync: openedFromSync) { Int($0) }
        clearEarlyJumps()
        installed = true
        history = early.merged(onto: restored, openingAt: page, readerMoved: readerMoved)
        let persister = ReaderJumpHistoryPersister<Int>(
            key: key, store: store, history: history, encode: { String($0) })
        if let place = location ?? early.location ?? page { persister.noteLocation(place) }
        persister.isPaused = isPaused
        persister.flush()
        self.persister = persister
    }

    /// A jump from `origin` to `target`. Every PDF source but read aloud and
    /// restore records (a PDF has no chapters, so a scrubber release is a jump).
    /// A nil origin means the opening place, not known yet.
    func recordJump(from origin: Int?, to target: Int, source: ReaderJumpSource) {
        let early = isOpeningKnown ? nil : earlyLocation
        if !isOpeningKnown { earlyLocation = target }
        guard source.recordsHistory else { return }
        // Before install: from where the reader went last, else the opening place.
        guard let from = origin ?? early else {
            openingJumpTarget = target
            return
        }
        guard from != target else { return }
        history.recordJump(from: from)
    }

    /// The reader navigated (see `navigations`).
    func noteNavigation() { navigations += 1 }

    /// Task 0160: where a jump leaves from. Nil (the opening place, settled at
    /// install) until the open has read the saved place: a page the deadline
    /// showed meanwhile is not the reader's place yet.
    func jumpOrigin(currentPage: Int) -> Int? {
        isOpeningKnown ? currentPage : nil
    }

    /// Task 0160: whether the reader moved during the open, so the saved page
    /// must not be applied: any navigation, or scrolling away from the page
    /// the deadline revealed.
    func readerMoved(earlyRevealPage: Int?, currentPage: Int) -> Bool {
        navigations > 0 || earlyRevealPage.map { $0 != currentPage } == true
    }

    /// The page to go to, or nil. Entries at `origin` or past the last page
    /// are dropped.
    func move(_ direction: ReadiumHistoryDirection, from origin: Int, pageCount: Int) -> Int? {
        // Before install the reader's page may still be the placeholder.
        let origin = isOpeningKnown ? origin : earlyLocation ?? origin
        var next = history
        while let target = next.pop(direction) {
            guard target != origin, (0..<pageCount).contains(target) else { continue }
            next.recordDeparture(from: origin, moving: direction)
            history = next
            navigations += 1
            if !isOpeningKnown { earlyLocation = target }
            return target
        }
        history = next
        return nil
    }

    func noteLocation(_ page: Int) {
        if isOpeningKnown { persister?.noteLocation(page) } else { earlyLocation = page }
    }

    /// Saves now. Before install, jumps made so far are saved on top of the
    /// saved history once the opening place is known; the task resolves when
    /// that save is queued.
    @discardableResult
    func flush() -> Task<Void, Never>? {
        if closed { return nil }
        if installed {
            persister?.flush()
            return nil
        }
        return saveEarlyJumps()
    }

    private var earlyJumps: PDFEarlyJumps {
        PDFEarlyJumps(back: history.back, forward: history.forward,
                      openingTarget: openingJumpTarget, location: earlyLocation)
    }

    private func clearEarlyJumps() {
        openingJumpTarget = nil
        earlyLocation = nil
    }

    /// Task 0160: queues the jumps made before install, on top of the saved
    /// history, once the open's load is done. Skipped if the open installs
    /// first (its own save has them). Saves of one book land in order.
    private func saveEarlyJumps() -> Task<Void, Never>? {
        guard !installed, !closed, !isPaused, let opening, !earlyJumps.isEmpty else { return nil }
        let prior = Self.pendingSaves[opening.key]
        let task = Task { [self] in
            await prior?.value
            let loaded = await opening.load.value
            // Installed meanwhile: its own save has everything (and `history`
            // is no longer early jumps).
            guard !installed else { return }
            let early = earlyJumps
            let page = loaded.position.locator?.page
            let restored = ReaderJumpHistoryPersister<Int>.restored(
                loaded.record, openingAt: page, openedFromSync: loaded.position.cameFromSync) { Int($0) }
            let merged = early.merged(onto: restored, openingAt: page, readerMoved: true)
            opening.store.save(ReaderJumpHistoryRecord(
                back: merged.back.map(String.init), forward: merged.forward.map(String.init),
                last: (early.location ?? page).map(String.init)), key: opening.key)
        }
        Self.registerPendingSave(task, key: opening.key)
        return task
    }

    /// `task` is now the book's last pending save: a later open waits for it.
    /// It must itself wait for the save it replaces.
    private static func registerPendingSave(_ task: Task<Void, Never>, key: String) {
        pendingSaves[key] = task
        Task {
            await task.value
            if pendingSaves[key] == task { pendingSaves[key] = nil }
        }
    }
}

/// Task 0159: notices PDFKit following an internal link. The link is found
/// when the touch begins (before PDFKit can move the page), and recorded when
/// the page actually changes shortly after, from the link's page to the page
/// PDFKit went to. Task 0160: a touch that turns into a drag or pinch is not
/// a link tap (PDFKit follows links only on a tap), so the scrolling it
/// causes is not recorded.
struct PDFLinkTracker {
    static let window: TimeInterval = 1.0
    private var touched: (fromPage: Int, at: TimeInterval)?
    private var followed = false

    mutating func linkTouched(onPage page: Int, at time: TimeInterval) {
        touched = (page, time)
        followed = false
    }

    /// The touch that began on a link started scrolling or zooming.
    mutating func gestureBegan() {
        touched = nil
    }

    /// The followed link, if this page change is the first one right after a
    /// link tap.
    mutating func pageChanged(to page: Int, at time: TimeInterval) -> PDFLinkJump? {
        guard let touched, !followed, time - touched.at <= Self.window,
              page != touched.fromPage else { return nil }
        followed = true
        return PDFLinkJump(fromPage: touched.fromPage, toPage: page)
    }

    /// A tap that touched a link does not also toggle the chrome.
    func suppressesTap(at time: TimeInterval) -> Bool {
        guard let touched else { return false }
        return time - touched.at <= Self.window
    }
}

/// Task 0159: an internal PDF link PDFKit followed by itself.
struct PDFLinkJump: Sendable, Equatable {
    let fromPage: Int
    let toPage: Int
}

#if canImport(UIKit)
extension PDFReaderContainerView {
    /// Task 0160: the book's saved history and its saved position with that
    /// position's provenance, read once for the open. Without a store the
    /// position comes from `fallbackPosition` (no provenance).
    nonisolated static func loadOpening(
        key: String, persistence: PersistenceActor?,
        fallbackPosition: @Sendable () async -> Locator?
    ) async -> PDFOpening {
        async let record = ReaderJumpHistoryStore.shared.load(key: key)
        let position: PersistenceActor.SavedPositionSnapshot
        if let persistence {
            position = (try? await persistence.savedPositionSnapshot(bookFingerprintKey: key))
                ?? PersistenceActor.SavedPositionSnapshot()
        } else {
            position = PersistenceActor.SavedPositionSnapshot(locator: await fallbackPosition())
        }
        return PDFOpening(record: await record, position: position)
    }

    func recordLinkFollowed(_ note: Notification) {
        guard let link = note.object as? PDFLinkJump else { return }
        jumpHistory.noteNavigation()
        jumpHistory.recordJump(from: link.fromPage, to: link.toPage, source: .link)
    }

    /// Every PDF jump goes through here so it is recorded. Until the open has
    /// read the saved place the reader is not anywhere yet (even if the
    /// deadline showed a page): the jump leaves from the opening place,
    /// settled at install.
    func jump(toPage page: Int, source: ReaderJumpSource) {
        let origin = jumpHistory.jumpOrigin(currentPage: viewModel.currentPageIndex)
        jumpHistory.noteNavigation()
        jumpHistory.recordJump(from: origin, to: page, source: source)
        restoredPage = PDFPageRequest(page: page)
        PositionTrace.noteIntent(.programmatic(String(describing: source)))
        viewModel.navigate(to: page)
        PositionTrace.clearIntent()
    }

    /// A tap-zone page turn (`turn` moves `navigator`). Returns the page
    /// turned to, or nil when the page did not change (Previous on the first
    /// page, Next on the last): task 0165, that is not navigation, so it
    /// neither settles the opening page nor stops the saved page restoring.
    static func turnPage(
        navigator: PDFPageNavigator, viewModel: PDFReaderViewModel, history: PDFJumpHistory,
        turn: (BasePageNavigator) -> Void
    ) -> Int? {
        // Task 0160 review: a turn can come before the reveal sets the count.
        if navigator.totalPages != viewModel.totalPages { navigator.totalPages = viewModel.totalPages }
        let before = navigator.currentPage
        turn(navigator)
        let page = navigator.currentPage
        guard page != before else { return nil }
        history.noteNavigation()
        viewModel.navigate(to: page)
        return page
    }

    func moveInHistory(_ direction: ReadiumHistoryDirection) {
        guard let page = jumpHistory.move(
            direction, from: viewModel.currentPageIndex, pageCount: viewModel.totalPages) else { return }
        restoredPage = PDFPageRequest(page: page)
        viewModel.navigate(to: page)
    }
}
#endif
