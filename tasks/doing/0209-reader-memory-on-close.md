---
id: "0209"
title: Release reader memory on close (PDF double views, 63 MB after close)
owner: claude (worker vreader-0209, mini)
depends-on: "0205"
branch: task/0209-reader-memory-on-close
difficulty: Opus (memory, lifecycle)
---
# 0209: memory goes back down when a reader closes

## Why
0205 (#208) measurements (logs/0205-report.md, Part A):
- A PDF open keeps two PDFViews and two PDFDocuments alive.
- App footprint stays ~63 MB after a reader closes vs 28 MB at launch.
Eli (2026-12-13): memory should be "commensurate with the tasks we're doing and no
higher" — iOS reaps big background apps.

## Do
1. Fix the PDF double PDFView/PDFDocument (one live per open book).
2. Find what holds ~35 MB after close (prewarm pool web views, image caches, Readium
   publication/resource caches, URLCache, WKProcessPool) — use the 0205 footprint marks
   and leak test. Release what isn't needed on the library screen; keep the prewarm
   pool only if its cost is small (report MB vs open-time saved).
3. Extend the closed-reader leak test to PDF.

## Done when
PDF opens hold one view/document; footprint after close is near launch + justified
pool cost (numbers before/after); no open-speed regression.
