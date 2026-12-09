---
id: 0084
title: Slow open after a typography change (stale line fit)
owner: Codex (worker vreader-0084)
depends-on: 0081
branch: task/0084-linefit-recompute
---

# 0084 Perf: slow open after a typography change

Found in 0077. After the font, size or spacing changes, the saved line fit is stale, so
opening the book takes the slow `restoreSlowly` path.

## Work
- On the fast path, measure the line fit after the first page is laid out. Only nudge
  (re-layout) if it differs from the saved fit. Save the new fit.
- This touches the 0058/0081 fast-path contract. Keep the guarantee: no visible page
  jump and no clipped last line.
- Also consider adding viewport height to the fit key (0081 review P3).

## Tests
Perf-run before and after with a "change font size, back, reopen" scenario. Report open
time for that case and for a normal reopen (it must not get slower). Unit test for the
fit-compare/nudge decision.
