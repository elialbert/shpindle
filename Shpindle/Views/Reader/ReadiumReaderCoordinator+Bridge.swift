#if canImport(UIKit)
import ReadiumNavigator
import ReadiumShared
import WebKit

extension ReadiumReaderCoordinator {
    func bridgeAvailable(in navigator: EPUBNavigatorViewController) -> Bool {
        #if DEBUG
        // A script fault injected by the restore tests exercises the pull path.
        if scriptHangsForTests != nil || scriptGateForTests != nil { return false }
        #endif
        return ReaderBridge.enabled && navigator.publication.metadata.layout != .fixed
    }

    @discardableResult
    func bumpBridgeGeneration() -> Int? {
        guard let navigator = boundNavigator, bridgeAvailable(in: navigator) else { return nil }
        return readerBridge.bump(in: navigator.viewIfLoaded.flatMap(Self.pageWebView(in:)))
    }

    /// Use the visible spread and its live width every time, since Readium can
    /// replace it while this task is suspended.
    func nextBridgeSample(
        in navigator: EPUBNavigatorViewController, href: String?, generation: Int,
        timeout: Duration, settled: Bool = false,
        matching: @escaping @MainActor (ReaderBridgeRuntime.Sample) -> Bool = { _ in true }
    ) async -> ReaderBridgeRuntime.Sample? {
        guard bridgeAvailable(in: navigator) else { return nil }
        let current: @MainActor () -> ReaderBridgeRuntime.Sample? = { [weak self, weak navigator] in
            guard let self, let navigator, self.boundNavigator === navigator,
                  let webView = Self.pageWebView(in: navigator.view), !webView.isLoading,
                  let sample = self.readerBridge.sample(in: webView, settled: settled),
                  sample.message.generation >= max(generation, self.readerBridge.generation),
                  href == nil || href == sample.page.href,
                  let path = webView.url?.path,
                  InkDisplayedPage.matchHref(path: path, readingOrderHrefs: [sample.page.href]) != nil,
                  abs(sample.page.metrics.viewportWidth - webView.bounds.width) <= 1,
                  matching(sample)
            else { return nil }
            return sample
        }
        guard let result = await readerBridge.next(timeout: timeout, matching: current),
              !Task.isCancelled, let live = current(),
              result.message.instance == live.message.instance else { return nil }
        return live
    }

    func bridgeProgression(for target: ReadiumShared.Locator, in navigator: EPUBNavigatorViewController) -> Double? {
        guard !navigator.presentation.scroll, target.text.highlight == nil,
              target.locations.fragments.isEmpty,
              let progression = target.locations.progression,
              progression.isFinite, (0...1).contains(progression) else { return nil }
        return progression
    }
}
#endif
