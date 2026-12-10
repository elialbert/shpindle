---
id: 0098
title: Annotation sync follow-ups from #105 (perf, locator fixes)
owner: claude-sonnet (coordinator t1b)
depends-on: 0095
branch: task/0098-annotation-sync-followups
---

# 0098 — Annotation sync follow-ups (#105 review)

These are the non-design P2s and P3s from the review of #105 (0095 annotation sync). Keep the sync semantics unchanged except where an item below says otherwise.

## Scope
1. **Perf, N+1 on pull:** pull and snapshot apply (including ink tombstones and large `pruned`/`epoch_changed` snapshots) fetch per row. Prefetch states and local ids into dictionaries per batch.
2. **Perf, push rounds:** `claimAnnotationOpsForPush` and `annotationQueueCounts` re-fetch every state in each of the up to 8 push rounds. Use predicate fetches (dirty, pending delete or in-flight only) or fetch once per sync.
3. **Legacy hrefs (§16.12):** EPUB hrefs relative to the OPF are converted to container-root-relative before they are pushed. They are also converted back when pulled, if needed.
4. **Empty highlight text:** a highlight with empty `selectedText` and `textQuote` derives the text from the anchor where possible. Otherwise it omits `text.highlight` instead of sending "".
5. **`gone` on create:** log a line naming the kind and id. Keep the local deletion behaviour.
6. **Pruned sweep safety:** never delete local rows only because their server copy failed to parse.
7. **Delete answered by merged/conflict:** apply the server row before clearing the in-flight op, so a pending delete cannot be resurrected.
8. **Note size:** merged notes over 64 KiB are not truncated silently. Log a warning, or keep the local copy and skip that field.

## Gates
- The Fast test plan passes.
- New tests for items 1–8. For items 1–2, a test or benchmark showing the fetch count is constant per batch.

## Report
Changes per item, gates, tests, risks, and a phone check for Eli.
