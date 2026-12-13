---
id: 0182
title: Make the reader's bookmark button work end to end (save, show, jump, sync)
owner: claude (worker vreader-0182)
depends-on: 0173
branch: task/0182-bookmarks
---

# 0182 — reader bookmark button works end to end

Eli (2026-12-12): "i think the upper right bookmark button is broken in
shpindle rn. is it supposed to save and sync and all that? … get it working well."

Yes: bookmarks are a first-class annotation kind on the server
(`annotations.kind = bookmark`, spec §8 / push ops / `team_annotation`), and the
app has `Bookmark` model, `PersistenceActor+Bookmarks`, `BookmarkListViewModel`.
Something between the top-right reader button and that pipeline is broken.

## Do

1. **Root-cause first.** Reproduce on the iPhone 17 Pro sim (EPUB, then PDF):
   tap the top-right bookmark button and record what actually happens (no-op?
   saves but icon doesn't fill? saved at wrong location? lost on reopen?
   never pushed?). Write the cause in the report before fixing. Check whether
   the Readium vendoring (#182) or the content-anchor work (0173) broke it.
2. **Toggle on the current page:** tap adds a bookmark at the current
   location (title = chapter/section title or page label); the icon shows
   filled whenever the visible page/spread has a bookmark, and updates on page
   turn and on reopen. Tapping a filled icon removes it.
3. **List + jump:** bookmarks appear wherever the app lists them (TOC/
   bookmarks tab), sorted by position; tapping one jumps to the right place,
   including after reflow (font size change) and for PDFs.
4. **Sync:** creates and deletes go through the normal annotation push
   (`kind: bookmark`, tombstone on delete) and arrive on pull on a second
   device; teammate bookmarks follow whatever rule the app already uses for
   teammate annotations (don't add new UI for them). Check the dev server
   (8028) round trip in an integration test if the existing harness allows.
5. Keep the fix scoped to bookmarks; log anything else you find in the report.

## Acceptance

- A failing test first for each bug found (unit for the store/view model,
  ReaderIntegration for the button → persist → icon state → reopen path).
- Fast suite + deploy gate (ReaderRender + ReaderIntegration) green.
- Report: root cause, what was broken vs. never built, phone check steps for
  Eli (add, see filled icon, turn away/back, reopen, delete, check on a 2nd
  device or after reinstall+sync).
