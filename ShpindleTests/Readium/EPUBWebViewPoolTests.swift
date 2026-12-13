// Task 0185: web views made while the library is on screen, so a book open
// doesn't wait for WebKit to start their WebContent processes.

import Foundation
import Testing
import UIKit
import WebKit
@testable import ReadiumNavigator
import ReadiumShared
@testable import Shpindle

@MainActor
@Suite("EPUBWebViewPool — prewarmed reader web views", .serialized)
struct EPUBWebViewPoolTests {
    init() { EPUBWebViewPool.drain() }

    @Test func prewarmFillsToCapacityOnceAndDrainEmpties() {
        defer { EPUBWebViewPool.drain() }
        EPUBWebViewPool.prewarm()
        #expect(EPUBWebViewPool.count == EPUBWebViewPool.capacity)
        EPUBWebViewPool.prewarm()
        #expect(EPUBWebViewPool.count == EPUBWebViewPool.capacity)
        EPUBWebViewPool.drain()
        #expect(EPUBWebViewPool.count == 0)
    }

    @Test func aMemoryWarningReleasesTheWaitingViews() {
        defer { EPUBWebViewPool.drain() }
        EPUBWebViewPool.prewarm()
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        #expect(EPUBWebViewPool.count == 0)
    }

    @Test func anEmptyPoolOrAnotherSchemeGivesNoView() {
        defer { EPUBWebViewPool.drain() }
        let actions = editingActions()
        #expect(EPUBWebViewPool.take(server: server(), editingActions: actions) == nil)
        EPUBWebViewPool.prewarm()
        let other = WebViewServer(scheme: "other", formatSniffer: DefaultFormatSniffer())
        #expect(EPUBWebViewPool.take(server: other, editingActions: actions) == nil)
        #expect(EPUBWebViewPool.count == EPUBWebViewPool.capacity)
    }

    @Test func aTakenViewLoadsThroughTheNavigatorServer() async throws {
        defer { EPUBWebViewPool.drain() }
        let server = server()
        let page = try htmlFile("<p id=x>served page</p>")
        let url = server.serve(file: page, at: "doc.html")
        let actions = editingActions()
        EPUBWebViewPool.prewarm()
        let webView = try #require(EPUBWebViewPool.take(server: server, editingActions: actions))
        #expect(EPUBWebViewPool.count == EPUBWebViewPool.capacity - 1)
        #expect(webView.editingActions === actions)

        let outcome = try await NavigationWait.load(url.url, in: webView)
        #expect(outcome == nil)
        let text = try await webView.evaluateJavaScript("document.getElementById('x').textContent") as? String
        #expect(text == "served page")
    }

    @Test func aViewWhoseServerIsGoneServesNothing() async throws {
        defer { EPUBWebViewPool.drain() }
        EPUBWebViewPool.prewarm()
        weak var weakServer: WebViewServer?
        let taken: (WebView, URL) = try {
            let server = server()
            weakServer = server
            let url = server.serve(file: try htmlFile("<p>x</p>"), at: "doc.html").url
            let webView = try #require(EPUBWebViewPool.take(server: server, editingActions: editingActions()))
            return (webView, url)
        }()
        // The navigator (and its server) went away before the page loaded:
        // the pooled view must not have kept the server alive.
        #expect(weakServer == nil)
        let outcome = try await NavigationWait.load(taken.1, in: taken.0)
        // The forwarding handler's own failure, not a WebContent crash.
        #expect((outcome as? URLError)?.code == .resourceUnavailable)
    }

    @Test func libraryPrewarmsOnlyWhenItHoldsAnEPUB() {
        defer { EPUBWebViewPool.drain() }
        ReaderWebViewPrewarm.libraryShown(formats: ["pdf", "PDF"])
        #expect(EPUBWebViewPool.count == 0)
        ReaderWebViewPrewarm.libraryShown(formats: ["pdf", "EPUB"])
        #expect(EPUBWebViewPool.count == EPUBWebViewPool.capacity)
    }

    // MARK: - Helpers

    private func editingActions() -> EditingActionsController {
        EditingActionsController(actions: [], publication: Publication(manifest: .init(metadata: .init(title: "t"))))
    }

    private func server() -> WebViewServer {
        WebViewServer(scheme: "readium", formatSniffer: DefaultFormatSniffer())
    }

    private func htmlFile(_ body: String) throws -> FileURL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("doc.html")
        try Data("<!doctype html><html><body>\(body)</body></html>".utf8).write(to: file)
        return try #require(file.fileURL)
    }
}

/// Loads a URL and reports the failure, or nil when the navigation finished.
@MainActor
private final class NavigationWait: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Error?, Never>?

    static func load(_ url: URL, in webView: WKWebView) async throws -> Error? {
        let wait = NavigationWait()
        webView.navigationDelegate = wait
        defer { webView.navigationDelegate = nil }
        return await withCheckedContinuation { continuation in
            wait.continuation = continuation
            webView.load(URLRequest(url: url))
        }
    }

    private func finish(_ error: Error?) {
        continuation?.resume(returning: error)
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(nil) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(URLError(.cannotLoadFromNetwork, userInfo: [NSLocalizedDescriptionKey: "WebContent process terminated"]))
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(error)
    }
}
