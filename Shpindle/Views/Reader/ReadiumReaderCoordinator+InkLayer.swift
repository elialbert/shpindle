// Purpose: Task 0026 — mounts the read-only ink layer inside Readium's
// navigator view and tells it which page is on screen right after each turn.
// `PageTurnDriver` slides every navigator subview, so ink mounted here moves
// with the page for tap and swipe turns, and a cancelled swipe's turn-back
// re-probes the original page before the old-page snapshot is removed.
//
// Key decisions:
// - The layer view is added once Readium's pagination view exists: Readium
//   adds it asynchronously, after loading positions, and would otherwise
//   cover the layer. Readium has no callback for that, so the mount polls
//   briefly. Waiting for the first `locationDidChange` instead left a book
//   reopened with ink showing none for seconds, since Readium holds that
//   callback until its navigator is idle.
// - The probe runs inside the page-turn closure, before the driver's paint
//   wait, so the incoming page already shows its own ink when it slides in.
//   The outgoing snapshot already contains the old page's ink.
// - WebKit can report the pre-turn scroll position for a moment after a
//   native scroll, so the probe retries until the page differs from the one
//   shown before the turn. If it never does, the layer shows no ink until the
//   next measurement rather than the previous page's ink. If no probe returns
//   a page at all (Readium's fixed-layout spreads), ink follows the locator.
//
// @coordinates-with: ReadiumReaderCoordinator.swift, ReadiumEPUBHost+Navigation.swift,
//   InkPageLayerModel.swift, InkPageLayerView.swift, InkDisplayedPage.swift

#if canImport(UIKit)
import SwiftUI
import UIKit
import ReadiumNavigator

/// The hosted ink layer and the page it last showed.
@MainActor
final class InkLayerMount {
    let model: InkPageLayerModel
    let host: UIHostingController<InkPageLayerView>
    var shownPage: InkDisplayedPage?
    var mountTask: Task<Void, Never>?

    init(model: InkPageLayerModel) {
        self.model = model
        host = UIHostingController(rootView: InkPageLayerView(model: model))
    }
}

extension ReadiumReaderCoordinator {

    static let inkProbeAttempts = 6
    static let inkProbeRetryNanoseconds: UInt64 = 16_000_000
    static let inkMountPollNanoseconds: UInt64 = 50_000_000
    static let inkMountPollAttempts = 600

    /// Prepares the ink layer and mounts it as soon as Readium's pagination
    /// view exists. `locationDidChange` also calls `addInkLayerViewIfNeeded`.
    func installInkLayer(_ model: InkPageLayerModel, on navigator: EPUBNavigatorViewController) {
        removeInkLayer()
        let mount = InkLayerMount(model: model)
        mount.host.safeAreaRegions = []
        inkLayerMount = mount
        mount.mountTask = Task { [weak self] in
            for _ in 0..<Self.inkMountPollAttempts {
                guard let self, inkLayerMount === mount, mount.host.parent == nil else { return }
                addInkLayerViewIfNeeded()
                if mount.host.parent != nil { return }
                do { try await Task.sleep(nanoseconds: Self.inkMountPollNanoseconds) } catch { return }
            }
        }
    }

    /// Adds the ink layer as the navigator view's top subview, once Readium's
    /// pagination view is there to cover. No turn can run before then:
    /// Readium's `go` waits for the same initialization.
    func addInkLayerViewIfNeeded() {
        guard let mount = inkLayerMount, let navigator = boundNavigator,
              mount.host.parent == nil, !navigator.view.subviews.isEmpty else { return }
        let view = mount.host.view!
        view.backgroundColor = .clear
        view.isOpaque = false
        view.isUserInteractionEnabled = false
        view.frame = navigator.view.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        navigator.addChild(mount.host)
        navigator.view.addSubview(view)
        mount.host.didMove(toParent: navigator)
    }

    func removeInkLayer() {
        guard let mount = inkLayerMount else { return }
        mount.mountTask?.cancel()
        if mount.host.parent != nil {
            mount.host.willMove(toParent: nil)
            mount.host.view.removeFromSuperview()
            mount.host.removeFromParent()
        }
        inkLayerMount = nil
    }

    /// After a page turn: identifies the page now on screen and shows its ink.
    func probeDisplayedPageAfterTurn() async {
        guard let mount = inkLayerMount else { return }
        // A measurement started before this turn would report the old page.
        inkPaginationTask?.cancel()
        inkPaginationGeneration += 1
        let previous = mount.shownPage.map(InkTurnProbe.key)
        var results: [InkDisplayedPage?] = []
        for attempt in 0..<Self.inkProbeAttempts {
            if attempt > 0 {
                do { try await Task.sleep(nanoseconds: Self.inkProbeRetryNanoseconds) } catch { return }
            }
            results.append(await probeDisplayedPage())
            guard !Task.isCancelled, inkLayerMount === mount else { return }
            if isScriptUnanswered { break }
            if case let .turned(page) = InkTurnProbe.evaluate(results, previousKey: previous) {
                log.debug("Ink layer: page after turn probed on attempt \(attempt + 1, privacy: .public)")
                show(page, in: mount)
                return
            }
        }
        let outcome = InkTurnProbe.evaluate(results, previousKey: previous)
        if outcome == .samePage {
            log.warning("Ink layer: page after turn not identified; hiding ink until next measurement")
        } else {
            log.info("Ink layer: page probe unavailable after turn; following the locator")
        }
        mount.shownPage = nil
        mount.model.applyTurnProbe(outcome)
    }

    /// Takes a probe result measured outside a turn (location change, layout
    /// change). false when there is no layer or the page was not identified.
    @discardableResult
    func showMeasuredDisplayedPage(fromProbeResult value: Any?) -> Bool {
        guard let mount = inkLayerMount else { return false }
        guard let page = InkDisplayedPage.decode(from: value, readingOrderHrefs: readingOrderHrefs()) else {
            mount.model.measurementProbeFailed()
            return false
        }
        show(page, in: mount)
        return true
    }

    func show(_ page: InkDisplayedPage, in mount: InkLayerMount) {
        mount.shownPage = page
        mount.model.showDisplayedPage(page)
    }

    private func probeDisplayedPage() async -> InkDisplayedPage? {
        guard let navigator = boundNavigator else { return nil }
        guard case let .success(value) = await evaluate(InkDisplayedPage.probeScript, in: navigator) else {
            return nil
        }
        guard !Task.isCancelled, boundNavigator === navigator else { return nil }
        return InkDisplayedPage.decode(from: value, readingOrderHrefs: readingOrderHrefs())
    }

    private func readingOrderHrefs() -> [String] {
        boundNavigator?.publication.readingOrder.map(\.href) ?? []
    }
}
#endif
