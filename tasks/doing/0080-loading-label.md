---
id: 0080
title: Bottom progress label shows "Loading…" instead of 0% while the page loads
owner: Claude Sonnet (coordinator t1b) (coordinator t1b)
depends-on: []
branch: task/0080-loading-label
---

# 0080: "Loading…" instead of 0% while the page loads

Eli (2026-12-09): "when page is loading, instead of showing 0% on the bottom tiny text, show loading..."

## Scope
- Find the small bottom reader label (progress percent / page text) for EPUB, PDF and TXT readers.
- While the reader has no real location yet (book opening, restore in flight, chapter/spread loading before the first locator), show "Loading…" (localized string, same font/style) instead of "0%".
- Switch to the real percent/page as soon as the first real location arrives. A genuine 0% at the true start of a book after load must still read 0% (don't key off value == 0; key off "location not yet known / loading" state).
- VoiceOver label reads "Loading" while loading.
- No layout jump: the label width change must not shift other chrome.

## Gates
- Unit test for the label state (loading → percent, and true-start 0% after load).
- One UI test: open a book, assert the label is never "0%" before the first location, then shows a percent.
- Fast plan green; Air build green. Small diff.
