---
id: 0118
title: Global Display settings — remove the Scroll/Paged picker (EPUB scroll mode was removed in 0001)
owner: claude-sonnet (coordinator t1b)
depends-on:
branch: task/0118-display-no-scroll
---

# 0118 — No Scroll option in Settings › Display

Eli (2026-12-10, phone): "when i open the new main menu settings display settings, 'scroll' is back as an option - i thought we got rid of that toggle entirely?"

0001 (#4) removed EPUB scroll mode. In the reader, `ReaderSettingsPanel.showsLayoutPicker(for:)` hides the picker for EPUB. 0110 embedded the panel in main Settings with `bookFormat == nil`, and a nil format "keeps the picker", so the global Display page shows "Scroll | Paged", labelled "EPUB layout". The picker does nothing for EPUBs.

## Wanted
1. The embedded (global Settings › Display) panel never shows the layout picker or its footer.
2. The PDF reader's own panel keeps its Scroll/Paged choice, because PDFs still support it.
   - Rename its accessibility label and footer from "EPUB layout" to "PDF layout" (the footer should say page layout, not EPUB).
   - Owner may flip this later to remove PDF scroll too; don't do that now.
3. Check that nothing else on the embedded page is EPUB-only or format-gated and shown by mistake because of the nil format (e.g. text-dimming gating at line ~344). List what you checked.
4. Leave the `reader.page_layout` pref and its sync key (0111 / PR #119) alone. It still applies to PDFs.

## Gates
- Fast plan passes.
- Unit tests:
  - embedded panel → no layout picker;
  - PDF format → picker shown with the PDF label;
  - EPUB → hidden (existing test).
- Simulator screenshots in /Users/sara/factory-wt/shots-0118/: Settings › Display (light) and the PDF reader settings panel.

## Report
Usual `.task-report.md`.
