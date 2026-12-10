---
id: 0110
title: Display settings in the app's main Settings
owner: claude-sonnet (coordinator t1b)
depends-on: none
branch: task/0110-settings-display
---

# 0110 Change display settings without opening a book

Today theme, font and the other reading-display options can only be changed from inside an open book, through the reader's display/appearance sheet. The owner finds that unintuitive. Add a **Display** (or "Reading appearance") section to the app's main Settings screen that edits the **same** settings.

## Work
1. Find the reader's display settings UI and the store behind it (theme, font family, font size, margins, line/paragraph spacing, layout/scroll mode, and any others in that sheet).
2. In main Settings, add a Display entry that offers the same controls bound to the **same** store. There must be one source of truth: a change in Settings shows in the reader sheet and the next opened book, and the other way round.
   - Reuse the existing control views if they can be lifted out cleanly. Don't fork a second copy that can drift.
   - Include a small live preview (a sample paragraph styled with the current theme/font/size) if it's cheap; otherwise skip it and say so.
3. Per-book overrides: if the app has any (per-book font size, PDF-specific options, etc.), Settings edits the global defaults. Label the section so that's clear (for example a footer "Applies to all books; books with their own settings keep them"). Leave PDF-only controls out unless they're already global.
4. Theme also affects app chrome (library, settings) if it does today. Keep that behaviour.

## Tests / gates
- A unit test that a change through the Settings binding updates the shared store and that the reader picks up the value.
- A UI test: open Settings → Display, change the theme, open a book, and check the theme applied, with no reflow glitch.
- Screenshots, saved and listed in the report: Settings with the new Display row; the Display screen in light and dark; a book opened after the change.
- Use xcodegen (`/opt/homebrew/bin/xcodegen generate`) for any new files.
