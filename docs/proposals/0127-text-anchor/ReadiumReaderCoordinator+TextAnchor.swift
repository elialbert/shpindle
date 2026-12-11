// Purpose: Save the text at the top of the page with each position, and on
// reopen keep the page that holds it (task 0127). See ReadiumTextAnchor.swift
// for why a progression alone lands one page off after a relayout.
//
// Key decisions:
// - Saving: after a position is passed on, the page's text is read and the
//   anchored locator goes to the save alone (`onAnchoredLocation`). The other
//   listeners already had the position; only storage needs the text.
// - Reopening: once the progression restore has landed, and while the page is
//   still covered, the page holding the saved text is looked up. Usually it is
//   the page on screen and nothing moves. Otherwise the reader goes there and
//   that page's start is passed on instead of the saved progression.
// - One check per reopen. A check cut short by a relayout runs again when the
//   restore that follows ends.
//
// @coordinates-with: ReadiumTextAnchor.swift, ReadiumReaderCoordinator+Restore.swift,
//   ReadiumReaderCoordinator.swift

#if canImport(UIKit)
import Foundation
import ReadiumNavigator
import ReadiumShared

extension ReadiumReaderCoordinator {
    /// Reads the top of the page for a position just passed on, then hands the
    /// anchored locator to the save, unless the reader has moved on since.
    func anchorDeliveredLocation(_ locator: ReadiumShared.Locator) {
        guard onAnchoredLocation != nil, let navigator = boundNavigator,
              navigator.publication.metadata.layout != .fixed, !navigator.presentation.scroll else { return }
        anchorCaptureTask?.cancel()
        anchorCaptureTask = Task { @MainActor [weak self, weak navigator] in
            guard let self, let navigator else { return }
            let result = await self.evaluate(ReadiumTextAnchor.captureScript, in: navigator, limit: 500_000_000)
            guard !Task.isCancelled, self.restoreTarget == nil, self.lastDeliveredLocation == locator,
                  case let .success(value) = result,
                  let text = ReadiumTextAnchor.decodeCapture(value) else { return }
            self.onAnchoredLocation?(ReadiumTextAnchor.anchored(locator, with: text))
        }
    }

    /// Whether ending a restore at `reached` has to wait for the text check.
    /// Starts the check when it does; it ends the restore itself.
    func checkTextAnchorBeforeEnding(
        reached: ReadiumShared.Locator?, measuredPage: InkDisplayedPage?
    ) -> Bool {
        guard let reached, let anchor = restoreAnchor, anchorCheckTask == nil,
              let navigator = boundNavigator, navigator.publication.metadata.layout != .fixed,
              !navigator.presentation.scroll,
              InkAnchorBuilder.normalizeHref(reached.href.string)
                == InkAnchorBuilder.normalizeHref(restoreTarget?.href.string ?? "")
        else { return false }
        // The open probe's deadline would start a second restore meanwhile.
        cancelOpenProbe()
        anchorCheckTask = Task { @MainActor [weak self, weak navigator] in
            guard let self, let navigator else { return }
            let moved = await self.pageHoldingAnchor(anchor, from: reached, in: navigator)
            guard !Task.isCancelled, self.restoreTarget != nil else { return }
            self.anchorCheckTask = nil
            self.restoreAnchor = nil
            if let moved {
                ReaderOpenTrace.mark("anchorMoved")
                self.endRestore(reached: moved.locator, landedOn: moved.page)
            } else {
                self.endRestore(reached: reached, measuredPage: measuredPage)
            }
        }
        return true
    }

    /// The position of the page holding `anchor`, when that is not the page on
    /// screen and the reader got there. Nil leaves the page as it is.
    private func pageHoldingAnchor(
        _ anchor: ReadiumShared.Locator.Text, from reached: ReadiumShared.Locator,
        in navigator: EPUBNavigatorViewController
    ) async -> (locator: ReadiumShared.Locator, page: ReadiumTextAnchor.Page)? {
        guard let script = ReadiumTextAnchor.locateScript(anchor),
              case let .success(value) = await evaluate(script, in: navigator),
              !Task.isCancelled,
              let page = ReadiumTextAnchor.decodePage(value),
              let shown = await shownPage(in: navigator), !Task.isCancelled,
              shown != page.index else { return nil }
        let target = ReadiumTextAnchor.locator(reached, at: page)
        ReadiumTextAnchorLog.moved(from: shown, to: page, href: reached.href.string)
        guard await goForRestore(to: target, in: navigator), !Task.isCancelled,
              await shownPage(in: navigator) == page.index else { return nil }
        return (target, page)
    }

    private func shownPage(in navigator: EPUBNavigatorViewController) async -> Int? {
        guard case let .success(value) = await evaluate(InkDisplayedPage.probeScript, in: navigator),
              let page = InkDisplayedPage.decode(
                from: value, readingOrderHrefs: navigator.publication.readingOrder.map(\.href))
        else { return nil }
        return InkRenderedPagePagination.currentPageIndex(locatorProgression: nil, metrics: page.metrics)
    }

    /// Ends a restore on a page found by its text.
    private func endRestore(reached: ReadiumShared.Locator, landedOn page: ReadiumTextAnchor.Page) {
        endRestore(reached: reached)
        // Readium reports this page's start next; it is the place just passed on.
        openedPage = OpenedPage(
            href: InkAnchorBuilder.normalizeHref(reached.href.string), page: page.index, pageCount: page.count)
    }
}

/// The move is worth a line in any build: it means the saved place had shifted.
enum ReadiumTextAnchorLog {
    static func moved(from shown: Int, to page: ReadiumTextAnchor.Page, href: String) {
        AppLogger.reader.notice(
            "Reopen: saved text is on page \(page.index + 1, privacy: .public)/\(page.count, privacy: .public), progression showed \(shown + 1, privacy: .public) (\(href, privacy: .public))")
    }
}
#endif
