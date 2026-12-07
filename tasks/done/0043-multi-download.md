---
id: 0043
title: Multi-select download from the Shpindex library
owner: claude-sonnet (coordinator t1b)
depends-on: —
branch: task/0043-multi-download
---

# 0043 — Download several Shpindex books at once

Eli 2026-12-07: "on the list of books to download from shpindex on to the
app, there should be a checkbox on the left, or some way to download more than
one at once from a search."

## Wanted
- In the app's Shpindex library list (the remote books view), add a select
  mode: a Select button in the nav bar shows a checkbox on the left of each
  row. Rows already downloaded show as such and can't be selected.
- "Select all" acts on the current search/filter results. A bottom bar shows
  "Download N".
- Downloads run through the existing single-book download path, with bounded
  concurrency (2–3). Show per-row progress, and let it continue if the user
  leaves the screen if that's already supported. One failure doesn't stop the
  rest; failed rows are listed at the end with a retry.
- Leaving select mode or finishing clears the selection.

## Done when
- Build passes and Fast is green. Add unit tests for the selection model (filtering,
  select-all within search, excluding downloaded rows, concurrency/failure
  handling with a fake downloader).
- Simulator screenshot of select mode with a search active (no personal data:
  use the mock/fixture server).
