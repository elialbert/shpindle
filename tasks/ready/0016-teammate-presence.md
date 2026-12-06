---
id: 0016
title: Teammate presence - progress marker, page indicator, shaded highlights
owner: unassigned
depends-on: booksync 0014 and 0015 (teams, teammate read endpoints); vreader client-side sync (not built yet); 0014 (highlights/notes UI must be settled)
branch:
---

# 0016 — Teammate presence in the reader

**Blocked.** Do not start until booksync 0015 is merged, the vreader sync
client exists, and the design gate below is cleared.

## Product decisions (owner, 2026-12-06)

On a booksync team (shared library, own notes/positions), by default each
member sees the others' positions and annotations, read-only.

## Wanted

1. **Progress bar marker.** On the reader's progress slider (task 0002/0013),
   a small overlay marker per teammate showing their initial (e.g. "S"), at
   their `total_progression`. You can see she is about 10 pages ahead. Markers
   that would overlap stack or collapse (design decides).
2. **Same-page indicator.** When you reach the page a teammate is on, a small
   indicator or highlight shows she is on this page.
3. **Teammate annotations.** Teammates' highlights and notes render in a
   slightly different shade from your own, with a small initial badge. They
   are read-only: no edit/delete menu, and they never enter your own sync feed
   or local store as your rows.
4. Data from the booksync teammate endpoints (`GET /v1/team`,
   `/v1/books/{id}/team/positions`, `/v1/books/{id}/team/annotations`),
   refreshed on book open and on the sync cadence. Offline: show last known,
   no error UI. Solo user (no team): nothing renders.
5. A setting to hide teammate presence in vreader (conservative default: on,
   matching the server default; owner-may-flip).

## Design gate (rule 51)

All of this is new UI and **no committed bundle under `dev-docs/designs/`
depicts it** (checked: `vreader-fidelity-v1` has slider, highlight and
reader-navigation designs but nothing for teammate markers, badges or
shades). A `Design needed: teammate presence (progress markers, same-page
indicator, teammate highlight shade and badge) for reader` GH issue with
labels `enhancement`, `needs-design` is required first, and the bundle must
be committed before implementation. Per-teammate colour/shade slots must
come from the design and the server's colour slot.

## Done when

Unit tests for marker placement and same-page detection; simulator checks with
a two-user fixture server; the design bundle cited in the report.
