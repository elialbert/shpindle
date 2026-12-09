#if canImport(UIKit)
import WebKit

/// A content controller owns its handler for the lifetime of the spread.
@MainActor
private final class ReaderScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var runtime: ReaderBridgeRuntime?

    init(runtime: ReaderBridgeRuntime) { self.runtime = runtime }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        runtime?.receive(message)
    }
}

@MainActor
final class ReaderBridgeRuntime {
    struct Sample {
        let message: ReaderBridgeMessage
        let page: InkDisplayedPage
    }

    private final class Entry {
        let sample: Sample
        let settled: Sample?
        let requestedGeneration: Int

        init(sample: Sample, settled: Sample?, requestedGeneration: Int) {
            self.sample = sample
            self.settled = settled
            self.requestedGeneration = requestedGeneration
        }
    }

    private static let world = WKContentWorld.world(name: ReaderBridge.worldName)
    private let latest = NSMapTable<WKWebView, Entry>.weakToStrongObjects()
    private var state = ReaderBridgeState()
    private var waiters: [UUID: () -> Void] = [:]
    private var readingOrder: [String] = []
    private var hrefsByPath: [String: String] = [:]
    weak var coordinator: ReadiumReaderCoordinator?

    var generation: Int { state.generation }

    func install(in controller: WKUserContentController, readingOrder: @autoclosure () -> [String]) {
        if self.readingOrder.isEmpty { self.readingOrder = readingOrder() }
        controller.add(ReaderScriptMessageProxy(runtime: self), contentWorld: Self.world,
                       name: ReaderBridge.handlerName)
        controller.addUserScript(WKUserScript(
            source: ReaderBridge.source(generation: generation), injectionTime: .atDocumentEnd,
            forMainFrameOnly: true, in: Self.world))
    }

    func bump(in current: WKWebView?) -> Int {
        let generation = state.bump()
        if let current, latest.object(forKey: current) == nil { sendGeneration(to: current) }
        for webView in latest.keyEnumerator().allObjects.compactMap({ $0 as? WKWebView }) {
            sendGeneration(to: webView)
        }
        return generation
    }

    private func sendGeneration(to webView: WKWebView) {
        webView.callAsyncJavaScript(
            "window.__vrBridge?.setGen(g)", arguments: ["g": generation], in: nil,
            in: Self.world, completionHandler: nil)
    }

    func receive(_ raw: WKScriptMessage) {
        guard let coordinator, let navigator = coordinator.boundNavigator, let webView = raw.webView,
              webView.isDescendant(of: navigator.view), raw.frameInfo.isMainFrame else { return }
        #if DEBUG
        let time = PageTurnTrace.collectsExtras ? clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) : nil
        defer {
            if let time {
                PageTurnTrace.addExtra("bMessages")
                PageTurnTrace.addExtra("bHandlerCPU", Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - time) / 1_000_000)
            }
        }
        #endif
        guard let message = ReaderBridgeMessage(body: raw.body) else {
            #if DEBUG
            PageTurnTrace.addExtra("bMalformed")
            #endif
            return
        }
        guard let href = hrefsByPath[message.href]
                ?? InkDisplayedPage.matchHref(path: message.href, readingOrderHrefs: readingOrder) else {
            #if DEBUG
            PageTurnTrace.addExtra("bHrefDrop")
            #endif
            return
        }
        if hrefsByPath.count < 128 { hrefsByPath[message.href] = href }
        let previous = latest.object(forKey: webView)
        let sameInstance = previous?.sample.message.instance == message.instance
        let requested = sameInstance ? previous?.requestedGeneration ?? 0 : 0
        let needsGeneration = message.generation < generation && requested < generation
        if needsGeneration { sendGeneration(to: webView) }

        switch state.decide(message) {
        case .accept:
            let sample = Sample(message: message, page: InkDisplayedPage(href: href, metrics: message.pagination))
            let settled = message.kind == .reflow ? (sameInstance ? previous?.settled : nil) : sample
            latest.setObject(Entry(sample: sample, settled: settled, requestedGeneration: needsGeneration ? generation : requested),
                             forKey: webView)
            #if DEBUG
            if time != nil, ReadiumReaderCoordinator.pageWebView(in: navigator.view) !== webView {
                PageTurnTrace.addExtra("bOffscreen")
            }
            #endif
            for check in Array(waiters.values) { check() }
        case .staleGeneration:
            #if DEBUG
            PageTurnTrace.addExtra("bGenDrop")
            #endif
        case .duplicateSequence:
            #if DEBUG
            PageTurnTrace.addExtra("bSeqDrop")
            #endif
        }
    }

    func sample(in webView: WKWebView, settled: Bool = false) -> Sample? {
        guard let entry = latest.object(forKey: webView) else { return nil }
        if settled {
            // A later reflow can invalidate pagination from the settle event.
            guard let sample = entry.settled, sample.page == entry.sample.page,
                  sample.message.height == entry.sample.message.height else { return nil }
            return entry.sample
        }
        return entry.sample
    }

    /// Re-evaluate the current spread at each message. The initial check also
    /// handles a message that arrived before the task began waiting.
    func next(timeout: Duration, matching: @escaping @MainActor () -> Sample?) async -> Sample? {
        guard !Task.isCancelled else { return nil }
        if let sample = matching() { return sample }
        guard timeout > .zero else { return nil }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let timer = Task { [weak self] in
                    do { try await Task.sleep(for: timeout) } catch { return }
                    self?.waiters.removeValue(forKey: id)?()
                }
                waiters[id] = { [weak self] in
                    let expired = self?.waiters[id] == nil
                    let sample = expired ? nil : matching()
                    guard expired || sample != nil else { return }
                    self?.waiters.removeValue(forKey: id)
                    timer.cancel()
                    continuation.resume(returning: sample)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.waiters.removeValue(forKey: id)?() }
        }
    }

    func reset() {
        let pending = waiters
        waiters.removeAll()
        for finish in pending.values { finish() }
        latest.removeAllObjects()
        hrefsByPath.removeAll()
        readingOrder.removeAll()
        state = ReaderBridgeState()
    }
}
#endif
