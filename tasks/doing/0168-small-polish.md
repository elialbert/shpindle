---
id: 0168
title: Small polish: prune search history on book delete, low-light filter composes with publisher CSS, selection handles dim
owner: claude (coordinator t1b)
depends-on: none
branch: task/0168-small-polish
---

Small leftovers from #167 (0162) and #165 (0157), all low-risk.

## Do
1. Search history (`searchHistory.v1.<book>` UserDefaults keys) is removed when the book is deleted
   from the library (local and synced-delete paths).
2. EPUB low-light image brightness: compose with a publisher's own CSS `filter` instead of replacing it
   (e.g. a publisher `brightness(0.2)` must not get brighter at minimum brightness).
3. In low light, the selection tint and handles (currently bright orange) dim along with highlights,
   if the system API allows; if it doesn't, say so in the report and leave it.

## Acceptance
- [ ] Unit test for 1 through the production delete path; red first.
- [ ] For 2, a test on a fixture image with a publisher filter, through the production path: the computed filter includes both.
- [ ] Fast green; ReaderRender green.
- [ ] Phone-check steps in the report.
