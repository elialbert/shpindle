---
id: 0001
title: Remove EPUB scroll mode (custom WebView engine); paged Readium only
owner: claude (on the Air)
depends-on: PR #2 (fork setup)
branch: task/0001-remove-scroll-mode
---

# 0001 — Remove EPUB scroll mode

The owner decided (2026-12-05) to remove scroll mode entirely. EPUB reading
is paged, on Readium, only. The custom WebView scrolling engine is not
supported going forward. If scrolling comes back later, it will be Readium's
own `scroll` preference, not this engine.

## Deliverables

1. Remove the EPUB scroll layout: `EPUBLayoutPreference.scroll`, the custom
   WebView scroll engine and everything only it uses, the layout toggle in
   reader settings, and debug-bridge commands that only exist for scroll
   mode (`LayoutMode.scroll`, scroll-boundary commands, etc.).
2. Migration: a stored `scroll` preference (per book or global) decodes as
   paged without crashing. Saved positions from the scroll engine fall back
   gracefully (open at the chapter start, or the nearest equivalent), never
   crash. Check `ReadingModeMigration` and the locator types.
3. Leave other formats alone (TXT, Kindle/Foliate, PDF, etc.) even if they
   have their own scrolling. This task is EPUB scroll mode only. Unrelated
   `ScrollView` UI is not "scroll mode".
4. Tests: update or delete tests that covered the removed engine; add a
   regression test for decoding a stored `scroll` preference.

## Out of scope

Typography, the toolbar overlap, the progress slider, the table of contents.

## Done when

The app builds for the iOS Simulator, the affected unit tests pass via
`scripts/run-tests.sh`, a paged EPUB opens and turns pages in the simulator,
and no reader setting offers scroll mode.
