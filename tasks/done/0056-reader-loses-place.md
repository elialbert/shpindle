---
id: 0056
title: Reader loses place (stale position after restore; rotation to page 1)
owner: claude-sonnet (coordinator t1b)
depends-on: 0051 (ReaderRender harness, merged)
branch: task/0056-reader-loses-place
---

# 0056: reader loses your place (stale position after restore; rotation to page 1)

Priority: bug, smooth reading. Found by the 0051 ReaderRender harness (see the harness section in AGENTS.md).

## Bugs
1. **Stale position after a restore.** After opening at a saved position mid-chapter, the reported position can
   stay stale (the footer shows 0%). Closing then saves that stale position, and the next open lands on page 1.
   Intermittent. Unproven suspect: `finishRestore()` delivering `heldLocation`.
2. **Rotation drops to page 1.** Rotating, sometimes after a page turn, can leave the reader on page 1 for good.
   Intermittent (seen on video in 0051).

Both are currently non-strict `XCTExpectFailure`s in `ReaderRenderFrameTests`.

## Acceptance
- Root-cause both bugs, and say whether they share a cause.
- Fix them, and make sure a restore or relayout never persists a position it did not actually reach.
- Remove the matching `XCTExpectFailure`s, so ReaderRender guards these cases. Make them strict if a known
  intermittent part remains.
- Add a fast unit test for the position-persistence logic where possible.
- Don't regress 0049 (HUD tap after a drag), 0050 (open page turn, cover until restored) or 0053 (highlight flash).
- The Fast and ReaderRender plans pass on the Air, with the results in the report.
