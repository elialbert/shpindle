---
id: 0053
title: Highlight flashes (redrawn) when turning onto a page that has one
owner: claude (coordinator t1b)
depends-on: —
branch: task/0053-highlight-flash-on-page-turn
---

# 0053: Highlight flashes when turning onto its page (Eli 2026-12-07, phone, build 303bc764)

Eli: "on a page that has a regular highlight, there's a tiny flash of the highlight as if it's redrawn, as i turn onto that page. so that's a separate problem"

This is separate from 0050, which covers the open/restore page turn and ink flash.

When the reader turns onto a page with a regular (Readium decoration) highlight, the highlight blinks: it shows, disappears or changes, and is drawn again. A likely cause is that decorations are re-applied on every location change, which clears and re-adds them. That could come from `ReadiumDecorationHighlightAdapter` or the coordinator re-sending `apply(decorations:in:)` on each page or location update, or from a diffing miss such as unstable decoration IDs or a changed style that forces a redraw. Find the actual cause.

## Wanted
- Turning onto, or across, a page with an existing highlight never removes and re-adds its decoration. The highlight is simply there as the page slides in.
- Decorations are applied only when the set of highlights actually changes (add, edit, delete, or a chapter load) and use stable IDs, so Readium's diff is a no-op otherwise.
- Ink is unaffected, and 0050's behaviour is unaffected.

## Test first
- A failing test that records decoration applies and removes (a DEBUG hook or a spy on the adapter, plus a UI test with a fixture book that has a regular highlight). Paging onto and past the highlighted page must cause zero remove/re-add of that highlight.
- Keep Task0049HighlightPageHUDTests green.
