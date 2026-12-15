---
id: 0223
title: Annotations list marks what's ahead of you and hides spoilers
owner: claude (worker vreader-0223)
depends-on: none
branch: task/0223-annotations-spoilers
---

# 0223 Annotations: before/after the current page, spoiler-safe

## Why (Eli, 2026-12-14)
"when viewing notes/highlights in the annotations section, the ui should make it clear which are
before and after the current page, and make it easy to avoid spoilers." With team reading, the
list can show a teammate's highlights and notes from chapters you haven't read yet (and your own
from a previous read-through).

## Start reading
`Shpindle/Views/Reader/Annotations/` (HighlightsSheet*, AnnotationStreamBuilder/Item,
HighlightAnnotationCard), and how the sheet gets the reader's current locator/progression.

## Work (conservative defaults, owner-may-flip; note them in the report)
- A clear "You are here" marker row in the list at the current reading position (by
  progression/locator order, the same order the list already sorts by). Rows before it are read;
  rows after it are "ahead".
- Spoiler-safe by default: rows ahead of the current position are collapsed behind one row
  ("N ahead of you — Show"), with the text never rendered until shown (VoiceOver must not read it
  either). Showing them is per sheet open, not remembered, so spoilers stay hidden next time.
- Ahead rows, once shown, are visually distinct (dimmed or an "Ahead" tag) so the line stays clear.
- Applies to highlights, notes and bookmarks in the sheet, and to teammates' annotations if the
  sheet shows them. Search results inside the sheet (if any) obey the same hiding.
- Edge cases: no position yet (treat everything as read, no marker); position at the very start
  or end; an annotation exactly on the current page counts as read; the sheet opened from the
  library (no live reader) uses the saved position; Dynamic Type, dark mode, VoiceOver labels.
- Export is unchanged (exports everything).

## Tests
- Unit tests for the split (before/at/after, no position, start/end, mixed types).
- UI test: marker visible, ahead rows hidden until "Show", hidden text not in the accessibility tree.
- Screenshots (outside repo): marker + collapsed ahead row; ahead rows shown; dark mode.

## Done when
Tests green; phone check: open a book mid-way with highlights on both sides, see the marker and a
collapsed "ahead" row, tap Show, close and reopen the sheet: hidden again.
