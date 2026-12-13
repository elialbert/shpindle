---
id: 0194
title: Selection menu: let non-touch selections show a menu after a dismiss
owner: claude (coordinator t1b)
depends-on: 0184
branch: task/0194-selection-menu-nontouch-after-dismiss
---

# 0194 — post-dismiss guard vs. VoiceOver / keyboard selections

Follow-up from PR #191 (0184) round-2 review (agy, P2, deferred under the
2026-12-11 review-round cap).

0184 added a post-dismiss guard: after Close, an outside-tap dismiss or any
menu action, `SelectionMenuState.dismissed()` sets `isDismissed`, and
selection-menu requests are ignored until the next non-card `UITouch`
(`touchBegan()` is the only reset). This stops a late trailing EPUB
`selectionChanged` from resurrecting a closed menu, but a selection made
without a touch (hardware keyboard Shift+Arrow / Cmd+A, VoiceOver, Switch
Control, Full Keyboard Access) after the first dismiss in a reader session
gets no menu until the screen is touched. In PDF,
`PDFReaderContainerView.requestSelectionMenu(for:)` still sets
`pdfSelectionToken` (`isSelectionMenuActive = true`) while the presenter
drops the request, so the two go out of sync.

## Do

1. Clear `isDismissed` without needing a touch while keeping the
   resurrection guard. Options: clear it on `.readerSelectionPopoverCancelled`
   and have EPUB post that when Readium reports the selection cleared
   (`selectionDidChange` with nil); and/or bound the suppression to a short
   window covering the 50 ms throttle trailing post plus bridge latency; or
   clear it when a request carries a genuinely different selection than the
   dismissed one.
2. Keep PDF's `isSelectionMenuActive` in sync with what the presenter shows.
3. Unit tests: an untouched selection after `dismissed()` shows a menu; a
   late trailing request for the dismissed selection still does not.

## Acceptance

- Tests above, plus the existing SelectionMenuStateTests / SelectionMenuLatencyTests.
- Selection/menu UI tests (Task0010, Task0044, Task0059, Task0014) green.
- Fast plan green.
