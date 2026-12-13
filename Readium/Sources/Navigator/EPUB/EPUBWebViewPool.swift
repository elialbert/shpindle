//
//  Shpindle (task 0185): web views made ahead of a book open.
//
//  WebKit starts a WKWebView's WebContent process when the view is created,
//  not when it loads. Every spread used to get a new web view, so each open
//  waited for a fresh process (about 0.3 s on the simulator, two per open)
//  before WebKit even began the first navigation, and with accessibility on
//  (VoiceOver, Switch Control, XCUITest) the new process also loads WebCore's
//  accessibility bundle before it answers (about 0.9 s more on the
//  simulator). A web view made while the library is on screen has that work
//  done by the time a spread takes it.
//
//  The configuration of a WKWebView is fixed at creation, including its URL
//  scheme handler, and the navigator's `WebViewServer` only exists once a
//  book opens. Each pooled view therefore gets its own
//  `ForwardingSchemeHandler`, which the spread that takes the view points at
//  its navigator's server.
//

import Foundation
import QuartzCore
import UIKit
import WebKit

@MainActor public enum EPUBWebViewPool {
    /// Two spreads load on open: the current one and the preloaded neighbour.
    public static let capacity = 2

    /// The scheme `EPUBNavigatorViewModel` serves its content on.
    static let scheme = "readium"

    struct Entry {
        let webView: WebView
        let handler: ForwardingSchemeHandler
    }

    private static var entries: [Entry] = []
    private static var memoryWarningObserver: NSObjectProtocol?

    /// Shpindle (task 0208): when the pool last made views (`CACurrentMediaTime`
    /// seconds), nil until it does. Their WebContent processes start then; on a
    /// relaunch the first navigation waits for them, so the app's restore
    /// sample reports this against launch.
    public private(set) static var lastFilledAt: CFTimeInterval?

    /// Number of web views waiting to be taken.
    public static var count: Int { entries.count }

    /// Shpindle (task 0195): how many pooled views spreads have taken since
    /// launch. The app's open trace records the difference across an open.
    public private(set) static var takenCount = 0

    /// Tops the pool up to `capacity` (a no-op when it is full). Cheap to call
    /// repeatedly. Call it while nothing else is loading web content, e.g.
    /// when the library appears, so the processes start before a book opens.
    public static func prewarm() {
        observeMemoryWarnings()
        warmNetworkProcess()
        if entries.count < capacity { lastFilledAt = CACurrentMediaTime() }
        while entries.count < capacity {
            let handler = ForwardingSchemeHandler()
            let webView = WebView(editingActions: nil, configuration: makeConfiguration(schemeHandler: handler, scheme: scheme))
            entries.append(Entry(webView: webView, handler: handler))
        }
    }

    /// Releases the waiting web views and their processes. Views a spread
    /// already took are no longer in the pool and are left alone.
    public static func drain() {
        entries.removeAll()
    }

    /// The configuration every EPUB spread web view uses, with
    /// `schemeHandler` serving `scheme`.
    static func makeConfiguration(schemeHandler: WKURLSchemeHandler, scheme: String) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(schemeHandler, forURLScheme: scheme)
        config.mediaTypesRequiringUserActionForPlayback = .all

        // Disable the Apple Intelligence Writing tools in the web views.
        // See https://github.com/readium/swift-toolkit/issues/509#issuecomment-2577780749
        if #available(iOS 18.0, *) {
            config.writingToolsBehavior = .none
        }
        return config
    }

    /// A prewarmed web view serving `server`, or nil when the pool is empty
    /// or `server` uses another scheme. The caller owns the view.
    static func take(server: WebViewServer, editingActions: EditingActionsController) -> WebView? {
        guard server.scheme == scheme, !entries.isEmpty else { return nil }
        let entry = entries.removeFirst()
        takenCount += 1
        entry.handler.target = server
        entry.webView.editingActions = editingActions
        return entry.webView
    }

    private static var isNetworkProcessWarm = false

    /// WebKit starts its Network process on the first load of the app's
    /// session, and the WebContent process waits for it before it navigates
    /// (about 0.25 s on the simulator). Any website data store query starts it.
    private static func warmNetworkProcess() {
        guard !isNetworkProcessWarm else { return }
        isNetworkProcessWarm = true
        WKWebsiteDataStore.default().fetchDataRecords(ofTypes: [WKWebsiteDataTypeCookies]) { _ in }
    }

    private static func observeMemoryWarnings() {
        guard memoryWarningObserver == nil else { return }
        // UIKit posts it on the main thread; drain there synchronously, and
        // hop to main if anything ever posts it from elsewhere (the app's
        // `addMainActorObserver` pattern; `queue: .main` could deadlock).
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil
        ) { _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { drain() }
            } else {
                DispatchQueue.main.async { drain() }
            }
        }
    }
}

/// Serves a pooled web view's custom scheme through the navigator server set
/// when a spread takes the view. Until then (and after the server is gone)
/// every request fails.
@MainActor final class ForwardingSchemeHandler: NSObject, WKURLSchemeHandler {
    weak var target: WKURLSchemeHandler?

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let target else {
            urlSchemeTask.didFailWithError(URLError(.resourceUnavailable))
            return
        }
        target.webView(webView, start: urlSchemeTask)
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        target?.webView(webView, stop: urlSchemeTask)
    }
}
