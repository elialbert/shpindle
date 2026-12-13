// Purpose: Task 0197 — tell the reading-session tracker when the screen on show
// is the last of the book, so the book can be marked finished without a prompt.
//
// Key decisions:
// - Readium's positions are fixed-size chunks of the publication, so the last
//   screen of a short book can start before its last position (and a book of one
//   position never passes 98%). The position cannot say "this is the last
//   screen"; the page can: the last chapter's page has nothing scrolled past it.
// - Off the page-turn hot path: nothing runs unless the location is in the last
//   reading-order item, and then one small script runs after the turn is done.
// - A late answer is dropped: if the reader moved again (generation) or was torn
//   down (navigator gone) before the script replied, nothing is posted.
//
// @coordinates-with: ReadiumReaderCoordinator.swift (locationDidChange),
//   ReaderContainerView+ReadingSessions.swift (consumer), ReaderNotifications.swift

#if canImport(UIKit)
import Foundation
import ReadiumNavigator
import ReadiumShared

extension ReadiumReaderCoordinator {
    /// True when the page on show is the chapter's last (paged columns).
    nonisolated static let lastScreenScript = """
    (function () {
      var se = document.scrollingElement, w = window.innerWidth;
      return se.scrollWidth - Math.abs(window.scrollX) - w < 1;
    })()
    """

    /// Whether `locator` is in the book's last reading-order item.
    nonisolated static func isInLastItem(_ locator: ReadiumShared.Locator, of readingOrder: [ReadiumShared.Link]) -> Bool {
        guard let last = readingOrder.last else { return false }
        return locator.href.isEquivalentTo(last.url())
    }

    /// WebKit hands booleans back as numbers; accept either.
    nonisolated static func isTrue(_ value: Any) -> Bool {
        (value as? Bool) == true || (value as? NSNumber)?.boolValue == true || (value as? Int) == 1
    }

    func scheduleEndOfBookCheck(for locator: ReadiumShared.Locator) {
        endCheckGeneration += 1
        let generation = endCheckGeneration
        guard let navigator = boundNavigator, !navigator.presentation.scroll,
              Self.isInLastItem(locator, of: navigator.publication.readingOrder) else { return }
        Task { [weak self] in
            guard let self, case .success(let value) = await evaluate(Self.lastScreenScript, in: navigator),
                  generation == endCheckGeneration, boundNavigator === navigator else { return }
            var info = ReaderEventSource.userInfo(readerToken) ?? [:]
            info[ReaderEventSource.isLastScreenKey] = Self.isTrue(value)
            NotificationCenter.default.post(name: .readerReachedEnd, object: nil, userInfo: info)
        }
    }
}
#endif
