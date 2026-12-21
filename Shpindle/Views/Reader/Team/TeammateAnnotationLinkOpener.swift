// Purpose: Task 0245 — the reader's half of an Updates deep link: take the pending link for this
// book, go to the annotation, then present its card (the same card a tap on the highlight opens).
//
// Key decisions:
// - Cold reader: wait for the first position broadcast (the open position is settled) before the
//   jump, so the jump is not overwritten by the restore; a timeout keeps a slow book from hanging it.
// - Book already open: the request notification wakes this at once and it jumps straight away.
// - The card is posted only when the annotation is among the live teammate annotations (the
//   presenter shows nothing otherwise); the wait for the presence poll is bounded.
// - One run at a time, cancelled when the reader disappears, so a stale link never acts late.
//
// @coordinates-with: TeammateAnnotationLink.swift, TeammateAnnotationTap.swift, AnnotationThreadSheet.swift

import SwiftUI
import OSLog

struct TeammateAnnotationLinkOpener: ViewModifier {
    let controller: TeamPresenceController
    let bookKey: String
    /// Test seam: how long to wait for the reader's first position.
    var settleTimeout: Duration = .seconds(3)
    /// Test seam: how long to wait for the annotation to appear among the live ones.
    var presenceTimeout: Duration = .seconds(8)

    @State private var positionSeen = false
    @State private var run: Task<Void, Never>?
    #if DEBUG
    @State private var debugFired = false
    #endif
    @AppStorage(TeamPresenceController.enabledKey) private var presenceEnabled = true

    func body(content: Content) -> some View {
        content
            .onAppear { start(cold: true) }
            .onReceive(NotificationCenter.default.publisher(for: .readerPositionDidChange)) { _ in
                positionSeen = true
                #if DEBUG
                fireDebugLink()
                #endif
            }
            .onReceive(NotificationCenter.default.publisher(for: .teammateAnnotationLinkRequested)) { note in
                guard note.object as? String == bookKey else { return }
                start(cold: false)
            }
            .onDisappear { run?.cancel(); run = nil }
    }

    #if DEBUG
    /// UI-test seam: `--update-link-while-open=<annotation id>` files a link once the reader has
    /// settled, so the already-open path (a request arriving while the book is on screen) runs.
    private func fireDebugLink() {
        guard !debugFired,
              let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--update-link-while-open=") })
        else { return }
        let id = String(arg.dropFirst("--update-link-while-open=".count))
        guard let display = controller.annotationDisplays().first(where: { $0.id == id }) else { return }
        debugFired = true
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
        if cold { await wait(settleTimeout) { positionSeen } }
        guard !Task.isCancelled else { return }
        if let locator = link.locator {
            NotificationCenter.default.post(
                name: .readerNavigateToLocator, object: locator,
                userInfo: ReaderNavigationIntent.userInfo(.annotation))
        }
        let found = await wait(presenceTimeout) {
            presenceEnabled && controller.annotationDisplays().contains { $0.id == link.annotationId }
        }
        guard !Task.isCancelled else { return }
        if found {
            // Let the jump land before the card covers the page.
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            NotificationCenter.default.post(
                name: .teammateAnnotationTapped,
                object: TeammateAnnotationTapEvent(annotationId: link.annotationId, sourceRect: .zero))
        }
        TeammateAnnotationLinkCenter.logger.info(
            "deep link book=\(bookKey, privacy: .public) annotation=\(link.annotationId, privacy: .public) found=\(found) located=\(link.locator != nil) cardPresented=\(found) cold=\(cold)")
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
