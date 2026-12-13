// Purpose: Task 0185. Starts the EPUB reader's WebContent processes while the
// library is on screen, so opening a book doesn't wait for them (see
// `EPUBWebViewPool` in vendored Readium).
// Task 0195: the idle processes are released while a PDF is open and while
// the app is in the background; the library's deferred refill tops the pool
// up again on return or foreground, never while a reader is open or the app
// is in the background.
//
// @coordinates-with: LibraryView.swift, PDFReaderContainerView.swift,
//   Readium EPUBWebViewPool.swift

import Foundation
import ReadiumNavigator
import UIKit

@MainActor
enum ReaderWebViewPrewarm {
    /// On launch: past the library's first frame (the first web view sets
    /// WebKit up on the main thread).
    static let launchDelay: Duration = .milliseconds(100)
    /// On return from the reader: past the pop animation (~0.35 s) and the
    /// closed navigator's web-view teardown.
    static let readerClosedDelay: Duration = .milliseconds(500)

    /// Tops up the pool when the library holds an EPUB. A library with only
    /// PDFs never needs a web view, so it keeps no idle processes.
    static func libraryShown<Formats: Sequence<String>>(formats: Formats) {
        guard formats.contains(where: { $0.lowercased() == "epub" }) else { return }
        #if DEBUG
        // Task 0195: the "no pool" arm of scripts/perf-run.sh.
        if isDisabledForBenchmark { return }
        #endif
        EPUBWebViewPool.prewarm()
    }

    #if DEBUG
    static let isDisabledForBenchmark =
        ProcessInfo.processInfo.environment["SHPINDLE_NO_WEBVIEW_PREWARM"] == "1"
    #endif

    /// The launch prewarm, after `launchDelay`. Like the refill it is checked
    /// when it fires (review of PR #197): the app may have gone to the
    /// background (and drained) or a reader may have opened during the books
    /// load or the delay.
    static func launchPrewarm(
        sleep: DebounceSleep = DebounceSleeper.system,
        formats: () -> [String],
        isLibraryShowing: () -> Bool,
        isAppInBackground: () -> Bool = { UIApplication.shared.applicationState == .background }
    ) async {
        do { try await sleep(launchDelay) } catch { return }
        refill(formats: formats(), isLibraryShowing: isLibraryShowing(), isAppInBackground: isAppInBackground())
    }

    /// The deferred refill (after a reader closes or the app returns to the
    /// foreground). Checked when it fires, not when it was scheduled: a
    /// reader opened or the app left in the meantime, and the drain that
    /// came with it must stay.
    static func refill<Formats: Sequence<String>>(
        formats: Formats, isLibraryShowing: Bool, isAppInBackground: Bool
    ) {
        // Task 0205: not straight after a memory warning drained the pool.
        guard isLibraryShowing, !isAppInBackground, ReaderMemoryPressure.shared.allowsPoolRefill else { return }
        libraryShown(formats: formats)
    }

    /// Task 0205: a launch about to reopen the book left open. An EPUB (its
    /// fingerprint key names the format) gets its web views at once, before the
    /// library has loaded; the reader takes them from the pool.
    static func restoreStarting(bookKey: String?) {
        guard let bookKey, DocumentFingerprint(canonicalKey: bookKey)?.format == .epub else { return }
        libraryShown(formats: ["epub"])
    }

    /// Task 0208: a launch that will reopen an EPUB starts its web views as
    /// soon as UIKit connects the window scene, ~300 ms (simulator) before the
    /// library's first `.task` would. The relaunch's first navigation waits
    /// for their WebContent process, which takes over a second to come up
    /// while the app launches, so every ms it starts earlier comes off the
    /// time to the live page. Called from `App.init`: registering is safe
    /// there, but web views made before `UIApplicationMain` broke UIKit's
    /// touch handling (0205), hence the wait for the scene.
    static func startPoolWhenTheSceneConnects(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        restore: OpenBookRestore = OpenBookRestore(),
        notificationCenter: NotificationCenter = .default
    ) {
        #if DEBUG
        if ProcessInfo.processInfo.environment["SHPINDLE_NO_EARLY_RESTORE_POOL"] == "1" { return }
        #endif
        guard sceneConnectObserver == nil, OpenBookRestore.isEnabled(arguments: arguments), restore.isPending,
              let bookKey = restore.openBookKey,
              DocumentFingerprint(canonicalKey: bookKey)?.format == .epub else { return }
        // UIKit posts it on the main thread.
        sceneConnectObserver = notificationCenter.addObserver(
            forName: UIScene.willConnectNotification, object: nil, queue: nil
        ) { _ in
            MainActor.assumeIsolated {
                guard let observer = sceneConnectObserver else { return }
                notificationCenter.removeObserver(observer)
                sceneConnectObserver = nil
                restoreStarting(bookKey: bookKey)
            }
        }
    }

    private static var sceneConnectObserver: NSObjectProtocol?

    /// A PDF reader never uses the EPUB web views.
    static func pdfReaderOpened() {
        EPUBWebViewPool.drain()
    }

    /// Nothing opens from the background; the processes would only hold memory.
    static func appEnteredBackground() {
        EPUBWebViewPool.drain()
    }
}
