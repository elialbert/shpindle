// Purpose: Whether the page on screen holds the position a restore or relayout
// asked for (task 0056). Until it does, no position is passed on to be saved.
//
// @coordinates-with: ReadiumReaderCoordinator+Restore.swift, InkDisplayedPage.swift

import Foundation

enum ReadiumRestoreCheck {
    /// - Parameters:
    ///   - progression: nil when only the chapter can be checked (scrolled
    ///     layout, or a target that Readium finds by text or element id).
    ///   - viewWidth: a page laid out for another width is about to be replaced.
    static func isReached(
        href: String, progression: Double?, on page: InkDisplayedPage, viewWidth: Double
    ) -> Bool {
        let metrics = page.metrics
        guard abs(metrics.viewportWidth - viewWidth) <= 1,
              InkDisplayedPage.matchHref(path: page.href, readingOrderHrefs: [href]) != nil
        else { return false }
        guard let progression else { return true }
        // Readium snaps to the page holding the progression. A reported
        // progression is a page's exact start, hence the tolerance.
        let wanted = Int((progression * Double(metrics.pageCount) + 0.002).rounded(.down))
        let shown = Int((metrics.scrollOffsetX / metrics.viewportWidth).rounded())
        return shown == min(max(wanted, 0), metrics.pageCount - 1)
    }
}
