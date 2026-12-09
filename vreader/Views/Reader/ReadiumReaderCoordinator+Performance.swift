#if canImport(UIKit)
import Foundation
import ReadiumNavigator
import WebKit

extension ReadiumReaderCoordinator {
    func traceReturnToReader() {
        guard ReaderOpenTrace.performance == nil, let navigator = boundNavigator else { return }
        foregroundWatchdog?.cancel()
        foregroundPerformance?.finish(completed: false)
        let trace = ReaderPerformance(.foreground)
        foregroundPerformance = trace
        foregroundWatchdog = Task { [weak self, weak navigator] in
            while trace.elapsedMs < 12_000 {
                guard let self, let navigator, foregroundPerformance === trace else { return }
                // Readium can reload to the same locator without announcing it.
                // Observe the replacement document until it can provide a frame.
                probeWebFrame(in: navigator, trace: trace)
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
            guard let self, foregroundPerformance === trace else { return }
            trace.finish(completed: false)
            foregroundPerformance = nil
            foregroundWatchdog = nil
        }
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
            if foregroundPerformance === trace {
                foregroundWatchdog?.cancel()
                foregroundWatchdog = nil
                foregroundPerformance = nil
            }
        }
    }
}
#endif
