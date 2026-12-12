---
id: 0105
title: Sync follow-ups — position offers, annotation push/pull, teammate highlights (#108/#109/#110 P3s)
owner: claude-opus-5.5 (worker vreader-0105)
depends-on: 0104
branch: task/0105-sync-followups
---

# 0105 — Sync follow-ups bundle (#108, #109, #110 review P3s)

Small correctness fixes deferred from the reviews of #108 (teammate annotations), #109 (annotation push reentrancy) and #110 (position offers). The spec is `docs/specs/sync-protocol.md` in elialbert/shpindex. Verify each item on current main first; skip and report any that no longer apply. Each fix gets a unit test where one is feasible.

## Wanted
### Position offers (#110)
1. A sync that finishes before the Go/Stay answer commits can briefly re-show the offer, and Go then skips navigation. Make answering atomic with respect to the sync refresh. Go must always navigate.
2. Go marks the offer answered even if the local position write fails. Only mark it answered once the write succeeds; on failure keep the offer and log.
3. An open offer is not cleared when the server position is deleted (tombstone or book delete). Clear it.
4. An offer is not checked against `file_sha256`. Drop an offer whose book file hash differs from the local file (§16.6 / locator validity).
5. The offered PDF page is not bounds-checked. Clamp it or drop the offer if the page is out of range.
6. An epoch reset drops answered offers, so those revs could be re-offered. After an epoch reset the revs restart, so make sure an old answered offer can't suppress or resurrect a new one wrongly. Document the chosen behaviour in a code comment.
### Annotation push (#109)
7. Set `autosaveEnabled = false` on the discarded-pass ModelContext in `claimPendingOps`.
8. Log when `ShpindexEPUBContainerInfo.bounded` drops more than 20,000 entries.
9. A merged note of 64–128 KiB gets truncated to 64 KiB on the next local edit push. Check the server's note limit in the spec (§5/§8) and make the client limit match it. If they already match, report that.
### Teammate highlights (#108)
10. The EPUB overlap test is text-based: curly quotes, soft hyphens and NBSP can hide a real overlap. Normalise the punctuation and whitespace once per highlight (precompute it, which also fixes the O(L²) work on the main actor).
11. A passive (overlapped) teammate highlight loses its tap target across its whole quote. Limit the loss to the overlapping range if that's feasible. If it isn't, explain why in the report.
12. The card header always says "Teammate's highlight". Use the author label when one is available.

## Constraints
- Don't change the wire protocol or the schema. If a fix needs a schema change, stop and report.
- Annotation and position sync only. No unrelated refactors.

## Gates
- The Fast test plan passes (re-run after any rebase).
- `--plan ReaderRender` passes.
- New or changed unit tests for items 1–6, 9 and 10.
- Simulator check of the offer banner and the teammate card header, light and dark, with screenshot paths in the report.

## Report
One line per item: fixed / skipped (why), and the test name.
