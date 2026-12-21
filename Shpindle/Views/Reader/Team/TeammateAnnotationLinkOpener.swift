// Purpose: Task 0245 — the reader's half of an Updates deep link: take the pending link for this
// book, go to the annotation, then present its card (the same card a tap on the highlight opens).
//
// Key decisions:
// - The jump is re-posted until the reader reports a position on the annotation's chapter/page
//   (the navigator drops a request posted before it attaches); the card is presented only after
//   that landing, never over the saved page.
// - Book already open: the request notification wakes this at once.
// - The card is posted only when the annotation is among the live teammate annotations (the
//   presenter shows nothing otherwise); the wait for the presence poll is bounded.
// - One run at a time, cancelled when the reader disappears, so a stale link never acts late.
// - Task 0247: taking a link starts a visit (`ReaderVisit`); this reports the landing and every
//   position after it (page turns can make the visit reading), and ends the visit when the
//   reader goes away.
//
// @coordinates-with: TeammateAnnotationLink.swift, TeammateAnnotationTap.swift, AnnotationThreadSheet.swift

import SwiftUI
import OSLog

/// The positions the reader has reported while a link is pending (a reference, so the open task
/// sees events that arrive after it started).
@MainActor final class PositionLog {
    private(set) var count = 0
    private(set) var last: Locator?
    private(set) var visible: ClosedRange<Double>?
    func record(_ locator: Locator, visible: ClosedRange<Double>?) { count += 1; last = locator; self.visible = visible }

    var showsWholeChapter: Bool { (visible?.lowerBound ?? 1) <= 0.01 && (visible?.upperBound ?? 0) >= 0.99 }

    /// The latest position is on `target` within the chapter (see `TeammateAnnotationLinkOpener.landed`).
    func matches(_ target: Locator) -> Bool {
        guard let last else { return false }
        return TeammateAnnotationLinkOpener.landed(on: target, at: last, visible: visible)
    }
}

struct TeammateAnnotationLinkOpener: ViewModifier {
    let controller: TeamPresenceController
    let bookKey: String
    /// How long a jump stays pending while the navigator is not yet attached (a slow publication).
    var navigationTimeout: Duration = .seconds(45)
    /// How often the pending jump is re-posted.
    var retryInterval: Duration = .milliseconds(700)
    /// Test seam: how long to wait for the annotation to appear among the live ones.
    var presenceTimeout: Duration = .seconds(8)

    @State private var positions = PositionLog()
    @State private var run: Task<Void, Never>?
    #if DEBUG
    @State private var debugTask: Task<Void, Never>?
    #endif
    @AppStorage(TeamPresenceController.enabledKey) private var presenceEnabled = true
    /// Task 0247: the visit a taken link starts.
    var visit: ReaderVisit = .shared

    func body(content: Content) -> some View {
        content
            .onAppear {
                start(cold: true)
                #if DEBUG
                debugTask = Task { await fireDebugLink() }
                #endif
            }
            .onReceive(NotificationCenter.default.publisher(for: .readerPositionDidChange)) { note in
                guard let locator = note.object as? Locator else { return }
                positions.record(locator, visible: note.visibleRange)
                // Task 0247: the bus is app-wide; only this book's places count as its turns.
                if locator.bookFingerprint.canonicalKey == bookKey {
                    visit.notePosition(locator, forBook: bookKey)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .teammateAnnotationLinkRequested)) { note in
                guard note.object as? String == bookKey else { return }
                start(cold: false)
            }
            .onDisappear {
                run?.cancel(); run = nil
                visit.readerClosed(forBook: bookKey)
                #if DEBUG
                debugTask?.cancel(); debugTask = nil
                #endif
            }
    }

    #if DEBUG
    /// UI-test seam: `--update-link-while-open=<annotation id>` files a link once the reader has
    /// settled, so the already-open path (a request arriving while the book is on screen) runs.
    private func fireDebugLink() async {
        guard let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--update-link-while-open=") })
        else { return }
        let id = String(arg.dropFirst("--update-link-while-open=".count))
        // Only once the reader has settled on its saved place and the teammate notes are loaded.
        var display: TeammateAnnotationDisplay?
        await wait(.seconds(60)) {
            display = controller.annotationDisplays().first(where: { $0.id == id })
            return positions.count > 0 && display != nil
        }
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled, let display else { return }
        TeammateAnnotationLinkCenter.shared.request(
            TeammateAnnotationLink(fingerprintKey: bookKey, note: display.annotation))
    }
    #endif

    private func start(cold: Bool) {
        guard let link = TeammateAnnotationLinkCenter.shared.take(forBook: bookKey) else { return }
        visit.start(link)
        run?.cancel()
        run = Task { await open(link, cold: cold) }
    }

    private func open(_ link: TeammateAnnotationLink, cold: Bool) async {
        // P1 (PR 253): a jump posted before the navigator is attached is dropped, so the jump stays
        // pending: it is re-posted until the reader reports it is on the annotation's place.
        var landed = link.locator == nil
        if let target = link.locator {
            let deadline = ContinuousClock.now + navigationTimeout
            while !Task.isCancelled, !landed, ContinuousClock.now < deadline {
                // Round 2 (PR 253): the saved-position broadcast is not evidence of a jump. The
                // navigator is attached once it has reported a position (`ready`); only a jump
                // posted after that can have been accepted, and only a position at or after that
                // post, that matches the annotation within the chapter, counts as its landing.
                let ready = positions.count > 0
                let before = positions.count
                #if DEBUG
                ReaderRenderRecorder.deepLink("post", "ready=\(ready) count=\(before) last=\(positions.last?.href ?? "-")@\(positions.last?.progression ?? -1) visible=\(String(describing: positions.visible)) want=\(target.progression ?? -1)")
                #endif
                NotificationCenter.default.post(
                    name: .readerNavigateToLocator, object: target,
                    userInfo: ReaderNavigationIntent.userInfo(.annotation))
                guard ready else { try? await Task.sleep(for: retryInterval); continue }
                landed = await wait(retryInterval) {
                    positions.count > before && positions.matches(target)
                }
                // Readium does not re-report an unchanged place, and an earlier post may already have
                // been accepted: after a post made while ready, a reader verifiably on the
                // annotation's place (chapter, and page when it has a progression) has landed.
                if !landed, positions.matches(target) { landed = true }
            }
        }
        guard !Task.isCancelled else { return }
        // Task 0247: page turns away from here can make the visit reading (also when the jump
        // never landed: the reader is wherever it is, and moving on from there is reading).
        visit.landed(at: positions.last, forBook: bookKey)
        var found = false
        if landed {
            found = await wait(presenceTimeout) {
                presenceEnabled && controller.annotationDisplays().contains { $0.id == link.annotationId }
            }
        }
        guard !Task.isCancelled else { return }
        if found {
            // Let the landed page settle before the card covers it.
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            NotificationCenter.default.post(
                name: .teammateAnnotationTapped,
                object: TeammateAnnotationTapEvent(annotationId: link.annotationId, sourceRect: .zero))
        }
        TeammateAnnotationLinkCenter.logger.info(
            "deep link book=\(bookKey, privacy: .public) annotation=\(link.annotationId, privacy: .public) found=\(found) located=\(link.locator != nil) landed=\(landed) cardPresented=\(found) cold=\(cold)")
    }

    /// True when the reader's reported `position` is on the place `target` names: the same PDF page,
    /// or the same EPUB chapter (fragment and leading slashes ignored; a path suffix on a component
    /// boundary matches) AND, when the annotation has a progression, within one page of it (inside
    /// the visible range, or within its width of it). Without a progression the chapter is all
    /// there is to compare, unless the visible range is the whole chapter.
    nonisolated static func landed(on target: Locator, at position: Locator, visible: ClosedRange<Double>? = nil) -> Bool {
        if let page = target.page { return position.page == page }
        guard let want = target.href.map(Self.chapterPath), let have = position.href.map(Self.chapterPath),
              !want.isEmpty, !have.isEmpty,
              want == have || have.hasSuffix("/" + want) || want.hasSuffix("/" + have) else { return false }
        guard let wanted = target.progression else { return true }
        if let visible {
            let page = max(visible.upperBound - visible.lowerBound, 0.02)
            return wanted >= visible.lowerBound - page && wanted <= visible.upperBound + page
        }
        guard let have = position.progression else { return false }
        return abs(have - wanted) <= 0.05
    }

    nonisolated static func chapterPath(_ href: String) -> String {
        var path = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? href
        while path.hasPrefix("/") { path.removeFirst() }
        return path
    }

    /// Polls `condition` every 100 ms until true or `timeout`; returns whether it became true.
    @discardableResult
    private func wait(_ timeout: Duration, until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if Task.isCancelled || ContinuousClock.now >= deadline { return condition() }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }
}

extension View {
    func teammateAnnotationLinkOpener(controller: TeamPresenceController, bookKey: String) -> some View {
        modifier(TeammateAnnotationLinkOpener(controller: controller, bookKey: bookKey))
    }
}
