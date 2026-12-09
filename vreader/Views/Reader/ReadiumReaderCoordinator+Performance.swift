#if canImport(UIKit)
import Foundation
import ReadiumNavigator
import UIKit
import WebKit

extension ReadiumReaderCoordinator {
    func traceReturnToReader() {
        guard ReaderOpenTrace.performance == nil, let navigator = boundNavigator else { return }
        endForegroundTrace(completed: false)
        guard WebFrameProbePolicy.isSceneActive() else { return }
        let trace = ReaderPerformance(.foreground)
        foregroundPerformance = trace
        // Leaving the active state ends the trace: nothing paints in the
        // background, so polling there only queues JS calls.
        foregroundResignObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.foregroundPerformance === trace else { return }
                // An in-flight probe finishes on its own; its result lands on a finished trace.
                self.endForegroundTrace(completed: false)
            }
        }
        foregroundWatchdog = Task { [weak self, weak navigator] in
            await WebFrameProbePolicy.poll(
                elapsedMs: { trace.elapsedMs },
                isCurrent: { self?.foregroundPerformance === trace },
                isActive: WebFrameProbePolicy.isSceneActive,
                probe: {
                    guard let self, let navigator else { return false }
                    // Readium can reload to the same locator without announcing it.
                    // Single-flight: a probe still in flight is left to finish.
                    self.probeWebFrame(in: navigator, trace: trace)
                    return true
                }
            )
            guard let self, foregroundPerformance === trace else { return }
            endForegroundTrace(completed: false)
        }
    }

    /// Finishes the foreground trace (if any) and stops its polling.
    func endForegroundTrace(completed: Bool) {
        foregroundWatchdog?.cancel()
        foregroundWatchdog = nil
        if let observer = foregroundResignObserver { NotificationCenter.default.removeObserver(observer) }
        foregroundResignObserver = nil
        foregroundPerformance?.finish(completed: completed)
        foregroundPerformance = nil
    }

    #if DEBUG
    func traceDocumentIfNeeded(in navigator: EPUBNavigatorViewController) {
        guard ReaderPerformance.isBenchmarking,
              let webView = Self.pageWebView(in: navigator.view),
              let url = webView.url, url.scheme != "about",
              performanceDocuments.object(forKey: webView) != url as NSURL else { return }
        performanceDocuments.setObject(url as NSURL, forKey: webView)
        let open = openingPerformance
        openingPerformance = nil
        let trace = ReaderPerformance(open == nil ? .webDocument : .webDocumentOnOpen)
        probeWebFrame(in: navigator, trace: trace, opening: open)
    }
    #endif

    /// A frame opportunity in the visible document. Foreground retries wait
    /// for the current probe's completion or deadline.
    func probeWebFrame(
        in navigator: EPUBNavigatorViewController, trace: ReaderPerformance, opening: ReaderPerformance? = nil
    ) {
        // Nothing paints while the scene is inactive; a probe would only wait out its timeout.
        guard WebFrameProbePolicy.isSceneActive() else {
            if foregroundPerformance !== trace { trace.finish(completed: false) }
            return
        }
        guard webFrameProbeID == nil else {
            if foregroundPerformance !== trace { trace.finish(completed: false) }
            return
        }
        guard let webView = Self.pageWebView(in: navigator.view),
              let url = webView.url, url.scheme != "about" else {
            if foregroundPerformance !== trace { trace.finish(completed: false) }
            return
        }
        if foregroundPerformance === trace, webView.isLoading { return }
        let invoked = trace.elapsedMs
        let probeID = UUID()
        webFrameProbeID = probeID
        #if DEBUG
        Self.webFrameProbeCalls += 1
        #endif
        let watchdog = foregroundPerformance === trace ? nil : Task {
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            trace.finish(completed: false)
        }
        // Race the frame callback in JS so a suspended rAF does not occupy the
        // probe slot after the document becomes responsive again.
        webView.callAsyncJavaScript(
            """
            return await new Promise(resolve => {
                const timeout = setTimeout(() => resolve(null), 1500);
                requestAnimationFrame(() => requestAnimationFrame(() => {
                    clearTimeout(timeout);
                    if (document.readyState === "loading" || !document.body) { resolve(null); return; }
                    const nav = performance.getEntriesByType('navigation')[0];
                    const paint = performance.getEntriesByName('first-contentful-paint')[0];
                    resolve([Math.max(0, Date.now() - performance.timeOrigin),
                             nav?.responseEnd || 0, nav?.domContentLoadedEventEnd || 0,
                             nav?.loadEventEnd || 0, paint?.startTime || 0]);
                }));
            });
            """,
            arguments: [:], in: nil, in: .defaultClient
        ) { [weak self, weak navigator, weak webView] result in
            watchdog?.cancel()
            guard let self, self.webFrameProbeID == probeID else {
                trace.finish(completed: false)
                return
            }
            self.webFrameProbeID = nil
            guard let navigator, let webView,
                  Self.pageWebView(in: navigator.view) === webView, webView.url == url,
                  let numbers = (try? result.get()) as? [Double], numbers.count == 5 else {
                if self.foregroundPerformance !== trace { trace.finish(completed: false) }
                return
            }
            trace.metric("webFrameRoundTrip", ms: trace.elapsedMs - invoked)
            trace.metric("documentAge", ms: numbers[0])
            #if DEBUG
            if let opening {
                let origin = opening.elapsedMs - numbers[0]
                trace.metric("documentStartAfterOpenHandler", ms: origin)
                if let setup = opening.offset(for: "webScriptsSetup") {
                    trace.metric("documentStartAfterWebScripts", ms: origin - setup)
                }
            }
            #endif
            trace.metric("webResponseEnd", ms: numbers[1] > 0 ? numbers[1] : nil)
            trace.metric("webDOMReady", ms: numbers[2] > 0 ? numbers[2] : nil)
            trace.metric("webLoadEnd", ms: numbers[3] > 0 ? numbers[3] : nil)
            trace.metric("webFirstContentfulPaint", ms: numbers[4] > 0 ? numbers[4] : nil)
            trace.mark("webFrame")
            trace.finish()
            if foregroundPerformance === trace { endForegroundTrace(completed: true) }
        }
    }
}
#endif

/// Scene gating and the foreground poll loop, separated so tests can drive them.
@MainActor
enum WebFrameProbePolicy {
    static let deadlineMs: Double = 12_000
    static let interval: Duration = .milliseconds(150)

    /// Overridable in tests.
    static var isSceneActive: () -> Bool = { UIApplication.shared.applicationState == .active }

    /// Calls `probe` every `interval` until the deadline, the trace is superseded,
    /// the scene leaves `.active`, or `probe` reports its target is gone (false).
    static func poll(
        elapsedMs: () -> Double,
        isCurrent: () -> Bool,
        isActive: () -> Bool,
        interval: Duration = WebFrameProbePolicy.interval,
        probe: () -> Bool
    ) async {
        while elapsedMs() < deadlineMs {
            guard isCurrent(), isActive(), probe() else { return }
            do { try await Task.sleep(for: interval) } catch { return }
        }
    }
}
