// Purpose: DEBUG-only reopen diagnostic (task 0127). Logs, under the `reopen`
// category, what a reopen was asked to restore, the page it uncovered, the
// path the restore took, and the text at the top of that page; and on close,
// the position passed on last and the text that was on screen then. A close
// line and the next open's line should name the same text.
//
// Read it on a device with:
//   log stream --level info --predicate 'subsystem == "com.elialbert.shpindle" AND category == "reopen"'
//
// Key decisions:
// - The text is probed again a moment after the uncover: a page that reflows
//   after it is shown keeps its index but not its text.
// - Observes only. Never moves the page, and its scripts run through
//   `evaluateWithoutNoting`, so they never count as unanswered for a restore.
//
// @coordinates-with: ReadiumReaderCoordinator.swift, ReadiumReaderCoordinator+Restore.swift,
//   Readium ContentAnchor (task 0173),
//   ReaderFirstVisibleText.swift

#if DEBUG && canImport(UIKit)
import Foundation
import os
import ReadiumNavigator
import UIKit
import ReadiumShared

struct ReaderReopenDiagnostics {
    static let log = TailLogger(subsystem: "com.elialbert.shpindle", category: "reopen")
    /// Steps of the open trace that say which restore path ran.
    static let pathMarks: Set<String> = ["snapshotShown", "matched", "restoreFallback"]

    /// The locator a reopen was asked to restore, until its page is uncovered.
    var saved: ReadiumShared.Locator?
    /// The text at the top of the page when a location was last passed on.
    var lastText: String?
    var probe: Task<Void, Never>?
    /// Logs the place being left when the app goes away with the book open:
    /// iOS may kill it there, and the next launch reopens from that save.
    var backgroundObserver: NSObjectProtocol?

    static func describe(_ locator: ReadiumShared.Locator?) -> String {
        guard let locator else { return "none" }
        let progression = locator.locations.progression.map { String(format: "%.6f", $0) } ?? "nil"
        let total = locator.locations.totalProgression.map { String(format: "%.6f", $0) } ?? "nil"
        let position = locator.locations.position.map(String.init) ?? "nil"
        // Task 0173: the place in the text, when the locator carries one.
        let anchor = ContentAnchor(locator: locator).map {
            "\($0.offset)/\($0.length) \"\($0.suffix.prefix(24))\""
        } ?? "none"
        return "\(locator.href.string) p=\(progression) total=\(total) pos=\(position) anchor=\(anchor)"
    }
}

extension ReadiumReaderCoordinator {
    /// Task 0173: the content-anchor invariant. After every restore and
    /// relayout the anchor's character must be on the page on screen; a
    /// failure is logged loudly under `reopen`.
    func noteContentAnchor(_ check: ContentAnchorCheck) {
        anchorChecksForTests.append(check)
        let page = check.page.map { String($0 + 1) } ?? "?"
        let line = """
            anchor \(check.reason) \(check.href) visible=\(check.isVisible) \
            page=\(page) shown=\(check.currentPage + 1)/\(check.pageCount) \
            offset=\(check.offset) mode=\(check.mode) first=\(check.firstVisibleOffset.map(String.init) ?? "?")
            """
        if check.isVisible {
            ReaderReopenDiagnostics.log.notice("\(line, privacy: .public)")
        } else {
            anchorInvariantFailuresForTests += 1
            ReaderReopenDiagnostics.log.fault("ANCHOR INVARIANT FAILED: \(line, privacy: .public)")
        }
    }
}

extension ReadiumReaderCoordinator {
    func reopenDiagnosticsBegin(restoring: ReadiumShared.Locator?) {
        reopenDiagnostics.probe?.cancel()
        if let observer = reopenDiagnostics.backgroundObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        reopenDiagnostics = ReaderReopenDiagnostics(saved: restoring)
        reopenDiagnostics.backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reopenDiagnosticsLeaving("background") }
        }
        guard let restoring else { return }
        ReaderReopenDiagnostics.log.notice(
            "reopen saved \(ReaderReopenDiagnostics.describe(restoring), privacy: .public)")
    }

    /// The page was uncovered. Logs once per reopen.
    func reopenDiagnosticsRevealed() {
        guard let saved = reopenDiagnostics.saved, let navigator = boundNavigator else { return }
        reopenDiagnostics.saved = nil
        let path = ReaderOpenTrace.marks.map(\.name)
            .filter { ReaderReopenDiagnostics.pathMarks.contains($0) }.joined(separator: ",")
        reopenDiagnostics.probe = Task { @MainActor [weak self, weak navigator] in
            guard let self, let navigator else { return }
            let shown = await reopenShownPage(in: navigator)
            let text = await reopenFirstVisibleText(in: navigator)
            ReaderReopenDiagnostics.log.notice("""
                reopen shown \(shown, privacy: .public) path=\(path, privacy: .public) \
                restored=\(ReaderReopenDiagnostics.describe(self.lastDeliveredLocation), privacy: .public) \
                saved=\(ReaderReopenDiagnostics.describe(saved), privacy: .public) \
                text="\(text ?? "?", privacy: .public)"
                """)
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            let later = await reopenFirstVisibleText(in: navigator)
            guard later != text else { return }
            let laterPage = await self.reopenShownPage(in: navigator)
            ReaderReopenDiagnostics.log.notice("""
                reopen reflowed \(laterPage, privacy: .public) \
                text="\(later ?? "?", privacy: .public)" was="\(text ?? "?", privacy: .public)"
                """)
        }
    }

    /// A position was passed on to be saved: remember what it shows.
    func reopenDiagnosticsDelivered() {
        guard let navigator = boundNavigator else { return }
        Task { @MainActor [weak self, weak navigator] in
            guard let self, let navigator else { return }
            self.reopenDiagnostics.lastText = await self.reopenFirstVisibleText(in: navigator)
        }
    }

    func reopenDiagnosticsClose() {
        reopenDiagnostics.probe?.cancel()
        if let observer = reopenDiagnostics.backgroundObserver {
            NotificationCenter.default.removeObserver(observer)
            reopenDiagnostics.backgroundObserver = nil
        }
        // Closed before the page came up: nothing was shown to report.
        reopenDiagnostics.saved = nil
        reopenDiagnosticsLeaving("close")
    }

    /// The last position passed on (the one saved) and the text it showed.
    private func reopenDiagnosticsLeaving(_ why: String) {
        guard let last = lastDeliveredLocation else { return }
        ReaderReopenDiagnostics.log.notice("""
            reopen \(why, privacy: .public) last=\(ReaderReopenDiagnostics.describe(last), privacy: .public) \
            text="\(self.reopenDiagnostics.lastText ?? "?", privacy: .public)"
            """)
    }

    private func reopenFirstVisibleText(in navigator: EPUBNavigatorViewController) async -> String? {
        guard case let .success(value)? = await evaluateWithoutNoting(ReaderFirstVisibleText.script, in: navigator)
        else { return nil }
        return value as? String
    }

    private func reopenShownPage(in navigator: EPUBNavigatorViewController) async -> String {
        guard case let .success(value)? = await evaluateWithoutNoting(InkDisplayedPage.probeScript, in: navigator),
              let page = InkDisplayedPage.decode(
                from: value, readingOrderHrefs: navigator.publication.readingOrder.map(\.href))
        else { return "?" }
        let index = InkRenderedPagePagination.currentPageIndex(locatorProgression: nil, metrics: page.metrics)
        return "\(page.href) page \(index + 1)/\(page.metrics.pageCount)"
    }
}
#endif
