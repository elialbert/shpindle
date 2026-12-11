---
id: 0142
title: Annotation sync apply perf + push correctness (#105 deferred P2s)
owner: claude-opus (worker vreader-0142)
depends-on:
branch: task/0142-annotation-sync-perf
---

# 0142 — Annotation sync: batch prefetch and push correctness

Deferred from #105 (0095 annotation sync) review. Opus task (perf plus sync correctness).

## Scope
1. **N+1 on pull/snapshot apply (P2 perf):** applying a pull or snapshot page costs one fetch per row, ink tombstones included. Prefetch the affected local rows once per batch, keyed by id, and apply from that map.
2. **Push-round refetch (P2 perf):** `claimAnnotationOpsForPush` and `annotationQueueCounts` refetch every state on each of up to 8 push rounds. Fetch once per sync pass, or narrow the fetch with a predicate.
3. **Legacy OPF-relative hrefs (P2):** these are pushed as-is, but §16.12 of the shpindex spec wants them container-root-relative. Normalise on push. Leave stored local rows unchanged unless that is trivially safe.
4. **Empty `text.highlight` (P2):** one is pushed when `selectedText` and `textQuote` are both empty. Omit the field, or skip the push if it is required, whichever the spec says.

## Out of scope (owner-may-flip; leave as is)
- `epoch_changed` base_rev.
- Tenant-change eviction.
- The #105 P3s.

## Acceptance
- A unit test shows that applying an N-row page does a bounded number of fetches (O(1) per batch, not O(N)), via a counting seam or by measuring fetch calls.
- There are tests for the href normalisation and the empty-highlight cases.
- The Fast plan is green via `guirun buildq`. Report rough before and after timings for a large synthetic page, measured in a unit test and not as system load.
- No busy loops, stress tools or synthetic CPU load on the shared mini.
