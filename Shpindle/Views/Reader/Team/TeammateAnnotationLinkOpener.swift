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
//
// @coordinates-with: TeammateAnnotationLink.swift, TeammateAnnotationTap.swift, AnnotationThreadSheet.swift

import SwiftUI
import OSLog

/// The positions the reader has reported while a link is pending (a reference, so the open task
/// sees events that arrive after it started).
@MainActor final class PositionLog {
    private(set) var count = 0
    private(set) var last: Locator?
    func record(_ locator: Locator) { count += 1; last = locator }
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

    func body(content: Content) -> some View {
        content
            .onAppear {
                start(cold: true)
                #if DEBUG
                debugTask = Task { await fireDebugLink() }
                #endif
            }
            .onReceive(NotificationCenter.default.publisher(for: .readerPositionDidChange)) { note in
                if let locator = note.object as? Locator { positions.record(locator) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .teammateAnnotationLinkRequested)) { note in
                guard note.object as? String == bookKey else { return }
                start(cold: false)
            }
            .onDisappear {
                run?.cancel(); run = nil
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
                let before = positions.count
                NotificationCenter.default.post(
                    name: .readerNavigateToLocator, object: target,
                    userInfo: ReaderNavigationIntent.userInfo(.annotation))
                landed = await wait(retryInterval) {
                    positions.count > before && positions.last.map { Self.landed(on: target, at: $0) } == true
                }
                // Readium does not re-report an unchanged place, so a jump within the page already
                // shown makes no event. A post made after the navigator reported a position
                // (`before > 0`: it is attached and accepts jumps) that leaves the reader on the
                // target has landed. With no position yet the post may have been dropped: retry.
                if !landed, before > 0, let last = positions.last, Self.landed(on: target, at: last) { landed = true }
            }
        }
        guard !Task.isCancelled else { return }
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

    /// True when the reader's reported `position` is on the page `target` names: the same PDF page,
    /// or the same EPUB chapter (fragment and leading slashes ignored; a path suffix on a
    /// component boundary matches, as Readium and the wire can differ in prefix).
    nonisolated static func landed(on target: Locator, at position: Locator) -> Bool {
        if let page = target.page { return position.page == page }
        guard let want = target.href.map(Self.chapterPath), let have = position.href.map(Self.chapterPath),
              !want.isEmpty, !have.isEmpty else { return false }
        return want == have || have.hasSuffix("/" + want) || want.hasSuffix("/" + have)
    }

    nonisolated private static func chapterPath(_ href: String) -> String {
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
