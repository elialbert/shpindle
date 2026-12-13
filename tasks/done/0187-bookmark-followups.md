---
id: "0187"
title: Bookmark button review follow-ups (stale text/locator, correction vs queued turns, landed capture)
owner: claude (worker vreader-0187)
depends-on: "0182"
branch: task/0187-bookmark-followups
---
# 0187: PR #187 round-2 P2 follow-ups

From logs/vreader-pr187-review-fixes.md (Codex round 2), all P2:
1. ReadiumEPUBHost+Bookmarks save: two equal location reads do not prove the probed text belongs to that locator (Readium delays page-change notification 300 ms). Use a navigation generation or sample text and coordinates from the same live-page sample.
2. ReadiumReaderCoordinator+Bookmarks `afterPageTurns` -> PageTurnDriver.jump invalidates queued turns before the inner stillHere guard runs, so a declined correction can drop newer queued turns. Check a navigation-request generation before entering the queue.
3. `landed` is captured right after navigator.go returns but currentLocation updates async: a cross-chapter jump can fail the resource check, a same-chapter jump can fail stillHere, skipping the post-reflow correction. Await the matching destination location before capturing.
4. Finding 5 residue: reply parsing/result folding of the filled-state lookup still runs on main; move off main if cheap.
Each fix needs a test. Run targeted tests + Fast.
