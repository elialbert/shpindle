---
id: 0162
title: Search screen shows recent searches before you type
owner: claude-sonnet (coordinator t1b)
depends-on: none
branch: task/0162-search-history
---

## Goal
Eli 2026-12-11: "on the search screen, when you havent searched yet, it should show search
history. this can live on device only, not a big deal if it gets lost, no need to sync it."

## Do
- When the in-book search field is empty, show a "Recent searches" list in place of results.
- Tap a recent search to fill the field and run it (same as typing it and submitting).
- Record a query when a search is submitted or a result is opened, not on every keystroke.
  Trim it; ignore empty input; de-duplicate case-insensitively (move it to the top). Keep the newest 10.
- Swipe to delete one entry; a "Clear" button clears them all.
- Local only: UserDefaults (or the existing local prefs store), never synced, no migration needed.
- Default design calls (owner-may-flip, say so in the report): history is **per book** (keyed by
  the book's stable id); the list hides as soon as the field has text.
- Works for EPUB and PDF search. VoiceOver labels on the rows and the Clear button.

## Acceptance
- [ ] Unit tests: record/dedupe/cap/trim/clear/per-book keying.
- [ ] UI test: search "foo" → close search → reopen → "foo" listed → tap → results shown.
- [ ] Fast green; no change to open/turn timing.
