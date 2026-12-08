---
id: 0050
title: Opening a book shows the wrong page, then visibly turns (ink flashes)
owner: claude (coordinator t1b)
depends-on: —
branch: task/0050-open-visible-page-turn
---

# 0050 — Visible page turn after open; ink flashes (Eli 2026-12-07, phone, build f7b563e5)

Eli: "theres also still a page turn bug. the re-calculation is turning the page. so it starts on one page, then turns rhe page visibly. when rheres ink on the second page its even worse. it shows page N, flash of ink, ink goes away, page turns n+1, ink comes back"

So on open (#52 reopen restore, the PR #52 follow-up "~1 s flash of the previous page"): the reader first renders page N, then pagination/restore recalculates and turns to N+1 in view. Ink for N+1 is drawn over page N, cleared, then redrawn after the turn.

Wanted:
1. Root cause: why the first render lands on N (the locator restored before layout/pagination settles? progression vs position rounding? held location from #52?) and why ink is painted for the wrong page.
2. The reader must not show content until it is on the final restored page (e.g. keep it hidden/covered until restore finishes, or restore once after layout settles), and ink must only paint for the page actually shown.
3. Failing test first: UI test that reopens a fixture book saved mid-book (with ink on the saved page) and asserts the first visible page is the saved one with no intermediate page shown (e.g. a page-change counter or first-visible-locator log via a test hook), and ink present only after landing.

Don't regress 0047/Task0047ReopenPageTests, #51 image viewer, 0049.

Done when: tests fail before and pass after; build + Fast green; report names the root cause.
