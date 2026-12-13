// Task 0185: web views made while the library is on screen, so a book open
// doesn't wait for WebKit to start their WebContent processes.

import Foundation
import QuartzCore
import Testing
import UIKit
import WebKit
@testable import ReadiumNavigator
import ReadiumShared
@testable import Shpindle

@MainActor
@Suite("EPUBWebViewPool — prewarmed reader web views", .serialized)
struct EPUBWebViewPoolTests {
    init() {
        EPUBWebViewPool.drain()
        // Task 0205: the app's responder holds refills off after a warning.
        ReaderMemoryPressure.shared.forgetWarning()
    }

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

    // MARK: - Task 0205: a launch reopening a book

    @Test func aLaunchReopeningAnEPUBStartsThePoolAndOneReopeningAPDFDoesNot() {
        defer { EPUBWebViewPool.drain() }
        let sha = String(repeating: "a", count: 64)
        ReaderWebViewPrewarm.restoreStarting(bookKey: "pdf:\(sha):100")
        ReaderWebViewPrewarm.restoreStarting(bookKey: nil)
        ReaderWebViewPrewarm.restoreStarting(bookKey: "not a key")
        #expect(EPUBWebViewPool.count == 0)
        ReaderWebViewPrewarm.restoreStarting(bookKey: "epub:\(sha):100")
        #expect(EPUBWebViewPool.count == EPUBWebViewPool.capacity)
    }

    // MARK: - Task 0195: drain outside the library, refill on return

    @Test func backgroundDrainsAndARefillLandingInTheBackgroundDoesNothing() {
        defer { EPUBWebViewPool.drain() }
        ReaderWebViewPrewarm.libraryShown(formats: ["epub"])
        ReaderWebViewPrewarm.appEnteredBackground()
        #expect(EPUBWebViewPool.count == 0)
        // A refill scheduled before the app left (e.g. just after a reader
        // closed) lands while it is still in the background.
        ReaderWebViewPrewarm.refill(formats: ["epub"], isLibraryShowing: true, isAppInBackground: true)
        #expect(EPUBWebViewPool.count == 0)
        // Foreground with the library on screen.
        ReaderWebViewPrewarm.refill(formats: ["epub"], isLibraryShowing: true, isAppInBackground: false)
        #expect(EPUBWebViewPool.count == EPUBWebViewPool.capacity)
    }

    @Test func foregroundWhileAReaderIsOpenDoesNotRefill() {
        defer { EPUBWebViewPool.drain() }
        ReaderWebViewPrewarm.refill(formats: ["epub"], isLibraryShowing: false, isAppInBackground: false)
        #expect(EPUBWebViewPool.count == 0)
    }

    @Test func aPDFOpenDrainsAndAPendingRefillDoesNotLandAfterIt() {
        defer { EPUBWebViewPool.drain() }
        ReaderWebViewPrewarm.libraryShown(formats: ["epub", "pdf"])
        #expect(EPUBWebViewPool.count == EPUBWebViewPool.capacity)
        ReaderWebViewPrewarm.pdfReaderOpened()
        #expect(EPUBWebViewPool.count == 0)
        // The deferred refill from an earlier return fires while the PDF is open.
        ReaderWebViewPrewarm.refill(formats: ["epub", "pdf"], isLibraryShowing: false, isAppInBackground: false)
        #expect(EPUBWebViewPool.count == 0)
        // Back in the library.
        ReaderWebViewPrewarm.refill(formats: ["epub", "pdf"], isLibraryShowing: true, isAppInBackground: false)
        #expect(EPUBWebViewPool.count == EPUBWebViewPool.capacity)
    }

    @Test func aRefillForALibraryWithoutEPUBsKeepsNoViews() {
        defer { EPUBWebViewPool.drain() }
        ReaderWebViewPrewarm.refill(formats: ["pdf"], isLibraryShowing: true, isAppInBackground: false)
        #expect(EPUBWebViewPool.count == 0)
    }

    @Test func aDrainLeavesAViewASpreadAlreadyTookWorking() async throws {
        defer { EPUBWebViewPool.drain() }
        let server = server()
        let url = server.serve(file: try htmlFile("<p id=x>kept</p>"), at: "doc.html")
        EPUBWebViewPool.prewarm()
        let taken = try #require(EPUBWebViewPool.take(server: server, editingActions: editingActions()))
        ReaderWebViewPrewarm.appEnteredBackground()
        ReaderWebViewPrewarm.pdfReaderOpened()
        #expect(EPUBWebViewPool.count == 0)
        let outcome = try await NavigationWait.load(url.url, in: taken)
        #expect(outcome == nil)
        let text = try await taken.evaluateJavaScript("document.getElementById('x').textContent") as? String
        #expect(text == "kept")
    }

    @Test func takenCountCountsOnlyPooledViews() throws {
        defer { EPUBWebViewPool.drain() }
        let before = EPUBWebViewPool.takenCount
        _ = EPUBWebViewPool.take(server: server(), editingActions: editingActions())
        #expect(EPUBWebViewPool.takenCount == before)
        EPUBWebViewPool.prewarm()
        _ = try #require(EPUBWebViewPool.take(server: server(), editingActions: editingActions()))
        #expect(EPUBWebViewPool.takenCount == before + 1)
    }

    @Test func anEPUBOpenSampleRecordsThePoolAtTapAndTheViewsItTook() throws {
        defer { EPUBWebViewPool.drain(); ReaderPerformance.resetSamples() }
        ReaderPerformance.resetSamples()
        EPUBWebViewPool.prewarm()
        ReaderOpenTrace.begin(book: .stub(fingerprintKey: "epub:pool0195:\(UUID().uuidString)"))
        _ = try #require(EPUBWebViewPool.take(server: server(), editingActions: editingActions()))
        ReaderOpenTrace.end()
        let line = try #require(ReaderPerformance.exportText().split(separator: "\n").last { !$0.contains(#""operation":"memory""#) })
        let json = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        let phases = try #require(json["phasesMs"] as? [String: Double])
        #expect(phases["pooledWebViewsAtTap"] == Double(EPUBWebViewPool.capacity))
        #expect(phases["pooledWebViewsTaken"] == 1)
    }

    @Test func anOpenWithAnEmptyPoolRecordsZero() throws {
        defer { ReaderPerformance.resetSamples() }
        ReaderPerformance.resetSamples()
        ReaderOpenTrace.begin(book: .stub(fingerprintKey: "epub:pool0195:\(UUID().uuidString)"))
        ReaderOpenTrace.end()
        let line = try #require(ReaderPerformance.exportText().split(separator: "\n").last { !$0.contains(#""operation":"memory""#) })
        let json = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        let phases = try #require(json["phasesMs"] as? [String: Double])
        #expect(phases["pooledWebViewsAtTap"] == 0)
        #expect(phases["pooledWebViewsTaken"] == 0)
    }

    // MARK: - PR #197 review round 1

    @Test func backgroundBeforeThePendingLaunchPrewarmFiresKeepsThePoolEmpty() async {
        defer { EPUBWebViewPool.drain() }
        let clock = ManualSleeper()
        let state = AppStateBox()
        let launch = Task {
            await ReaderWebViewPrewarm.launchPrewarm(
                sleep: clock.sleep, formats: { ["epub"] }, isLibraryShowing: { true },
                isAppInBackground: { state.isInBackground })
        }
        await clock.waitUntilSleeping()
        state.isInBackground = true
        ReaderWebViewPrewarm.appEnteredBackground()
        await clock.fireAll()
        await launch.value
        #expect(EPUBWebViewPool.count == 0)
    }

    @Test func thePendingLaunchPrewarmFillsThePoolInTheForeground() async {
        defer { EPUBWebViewPool.drain() }
        let clock = ManualSleeper()
        let launch = Task {
            await ReaderWebViewPrewarm.launchPrewarm(
                sleep: clock.sleep, formats: { ["epub"] }, isLibraryShowing: { true },
                isAppInBackground: { false })
        }
        await clock.waitUntilSleeping()
        #expect(await clock.requested == [ReaderWebViewPrewarm.launchDelay])
        #expect(EPUBWebViewPool.count == 0)
        await clock.fireAll()
        await launch.value
        #expect(EPUBWebViewPool.count == EPUBWebViewPool.capacity)
    }

    @Test func aSupersededOpenSampleKeepsThePooledViewsItTook() throws {
        defer { EPUBWebViewPool.drain(); ReaderOpenTrace.end(completed: false); ReaderPerformance.resetSamples() }
        ReaderPerformance.resetSamples()
        EPUBWebViewPool.prewarm()
        ReaderOpenTrace.begin(book: .stub(fingerprintKey: "epub:pool0195a:\(UUID().uuidString)"))
        _ = try #require(EPUBWebViewPool.take(server: server(), editingActions: editingActions()))
        ReaderOpenTrace.begin(book: .stub(fingerprintKey: "epub:pool0195b:\(UUID().uuidString)"))
        let line = try #require(ReaderPerformance.exportText().split(separator: "\n").last { !$0.contains(#""operation":"memory""#) })
        let json = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        #expect(json["completed"] as? Bool == false)
        let phases = try #require(json["phasesMs"] as? [String: Double])
        #expect(phases["pooledWebViewsAtTap"] == Double(EPUBWebViewPool.capacity))
        #expect(phases["pooledWebViewsTaken"] == 1)
    }

    // MARK: - Task 0208: when the launch made the views a restore took

    @Test func thePoolRecordsWhenItLastMadeViews() throws {
        defer { EPUBWebViewPool.drain() }
        let before = CACurrentMediaTime()
        EPUBWebViewPool.prewarm()
        let filled = try #require(EPUBWebViewPool.lastFilledAt)
        #expect(filled >= before)
        // A full pool makes no views, so the time stays that of the fill.
        EPUBWebViewPool.prewarm()
        #expect(EPUBWebViewPool.lastFilledAt == filled)
    }

    @Test func aRestoreSampleReportsWhenTheLaunchMadeThePool() throws {
        let savedLaunch = ReaderPerformance.launchStarted
        defer {
            EPUBWebViewPool.drain(); ReaderOpenTrace.end(completed: false)
            ReaderPerformance.resetSamples(); ReaderPerformance.launchStarted = savedLaunch
        }
        ReaderPerformance.resetSamples()
        EPUBWebViewPool.drain()
        ReaderPerformance.launchStarted = CACurrentMediaTime()
        EPUBWebViewPool.prewarm()
        ReaderOpenTrace.begin(book: .stub(fingerprintKey: "epub:restore0208:\(UUID().uuidString)"), restoring: true)
        ReaderOpenTrace.end()
        let phases = try lastPhases(operation: "openRestore")
        let filled = try #require(phases["appInitToPoolFilled"])
        let restore = try #require(phases["appInitToRestore"])
        #expect(filled >= 0 && filled <= restore)
    }

    @Test func aRestoreWhosePoolPredatesTheLaunchReportsNoFillTime() throws {
        let savedLaunch = ReaderPerformance.launchStarted
        defer {
            EPUBWebViewPool.drain(); ReaderOpenTrace.end(completed: false)
            ReaderPerformance.resetSamples(); ReaderPerformance.launchStarted = savedLaunch
        }
        ReaderPerformance.resetSamples()
        EPUBWebViewPool.drain()
        EPUBWebViewPool.prewarm()
        ReaderPerformance.launchStarted = CACurrentMediaTime() + 0.001
        ReaderOpenTrace.begin(book: .stub(fingerprintKey: "epub:restore0208b:\(UUID().uuidString)"), restoring: true)
        ReaderOpenTrace.end()
        #expect(try lastPhases(operation: "openRestore")["appInitToPoolFilled"] == nil)
    }

    @Test func aNormalOpenSampleHasNoLaunchPoolTime() throws {
        defer { EPUBWebViewPool.drain(); ReaderPerformance.resetSamples() }
        ReaderPerformance.resetSamples()
        EPUBWebViewPool.prewarm()
        ReaderOpenTrace.begin(book: .stub(fingerprintKey: "epub:open0208:\(UUID().uuidString)"))
        ReaderOpenTrace.end()
        let line = try #require(ReaderPerformance.exportText().split(separator: "\n").last { !$0.contains(#""operation":"memory""#) })
        let json = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        let phases = try #require(json["phasesMs"] as? [String: Double])
        #expect(phases["appInitToPoolFilled"] == nil)
    }

    @Test func aLaunchReopeningAnEPUBStartsThePoolWhenTheSceneConnects() throws {
        defer { EPUBWebViewPool.drain() }
        let center = NotificationCenter()
        let restore = try pendingRestore("epub:\(String(repeating: "b", count: 64)):100")
        ReaderWebViewPrewarm.startPoolWhenTheSceneConnects(arguments: [], restore: restore, notificationCenter: center)
        #expect(EPUBWebViewPool.count == 0)
        center.post(name: UIScene.willConnectNotification, object: nil)
        #expect(EPUBWebViewPool.count == EPUBWebViewPool.capacity)
        // One-shot: a second scene (or a drain then another connect) makes nothing.
        EPUBWebViewPool.drain()
        center.post(name: UIScene.willConnectNotification, object: nil)
        #expect(EPUBWebViewPool.count == 0)
    }

    @Test(arguments: [
        (key: "pdf:\(String(repeating: "c", count: 64)):100", arguments: [String](), survived: true),
        (key: "epub:\(String(repeating: "d", count: 64)):100", arguments: [String](), survived: false),
        (key: "epub:\(String(repeating: "e", count: 64)):100", arguments: ["--no-restore-open-book"], survived: true),
        (key: "epub:\(String(repeating: "f", count: 64)):100", arguments: ["--uitesting"], survived: true),
    ])
    func aLaunchThatWillNotReopenAnEPUBMakesNoViewsAtSceneConnect(
        _ launch: (key: String, arguments: [String], survived: Bool)
    ) throws {
        defer { EPUBWebViewPool.drain() }
        let center = NotificationCenter()
        let restore = try pendingRestore(launch.key, survived: launch.survived)
        ReaderWebViewPrewarm.startPoolWhenTheSceneConnects(
            arguments: launch.arguments, restore: restore, notificationCenter: center)
        center.post(name: UIScene.willConnectNotification, object: nil)
        #expect(EPUBWebViewPool.count == 0)
    }

    private func pendingRestore(_ key: String, survived: Bool = true) throws -> OpenBookRestore {
        let suite = "EPUBWebViewPoolTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let restore = OpenBookRestore(defaults: defaults)
        restore.markOpening(key)
        if survived { restore.markSurvived(key) }
        return restore
    }

    private func lastPhases(operation: String) throws -> [String: Double] {
        let line = try #require(ReaderPerformance.exportText().split(separator: "\n").last {
            $0.contains("\"operation\":\"\(operation)\"")
        })
        let json = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        return try #require(json["phasesMs"] as? [String: Double])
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

@MainActor
private final class AppStateBox {
    var isInBackground = false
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
