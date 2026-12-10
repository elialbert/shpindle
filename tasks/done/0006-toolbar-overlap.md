---
id: 0006
title: Reader toolbars must not cover the text
owner: codex (coordinator t1b)
depends-on: PR #2 (fork setup)
branch: task/0006-toolbar-overlap
---

# 0006 — Reader toolbars must not cover the text

## Problem

With the reader's toolbars showing (not full screen), the text runs
underneath them: the top line is half hidden by the nav bar, and the bottom by
the slider and tab bar. In full screen the text is fine. Confirmed on an
iPhone on 2026-12-05.

## Wanted

The text never sits under the toolbars. Showing and hiding the toolbars
should **not** re-paginate or shift the text. Prefer layout that reserves
the toolbar areas (content insets equal to the larger of the safe area and
the toolbar height) and overlays only on the margins, or that otherwise
keeps the text fixed.

## Done when

Simulator screenshots with the toolbars shown and hidden show no overlap and
no text jump. A UI or snapshot test exists if feasible; if not, the report
says why.
