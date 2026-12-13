---
id: "0208"
title: Relaunch after a kill shows the live page as fast as a normal open
owner: claude (worker vreader-0208, mini)
depends-on: "0205"
branch: task/0208-relaunch-live-page-speed
difficulty: Opus (perf, WebKit process startup, lifecycle)
---
# 0208: cut launch-to-live-page after a jetsam kill (~2.1 s → ~normal open)

## Why
0205 (#208) goal was "relaunch no slower than a normal open"; it got 2.5–2.8 s → ~2.1 s
(sim, loaded mini). Saved-page picture shows at ~0.85 s; normal open ~0.55 s. The
remaining ~1.4 s is the first navigation in a fresh WebContent process. Eli: memory
reaping makes hard reloads "always slow and or buggy" — this is the slow half.

## Do
1. Measure on the device first (openRestore samples via the diagnostics perf upload)
   — sim numbers on a loaded mini may overstate it. Report device vs sim.
2. Break the ~1.4 s down (WebContent process launch, Readium resource server warm-up,
   first navigation, font/CSS load, pagination) and cut it: start the web view/process
   earlier in launch (prewarm pool from 0195 at app start when a book was left open),
   overlap server start with UI restore, avoid serial waits.
3. Keep the restored position exact (0205 restore-flag/kill-point tests stay green).

## Done when
Launch-to-live-page within ~1.2× a normal open on the device (or a clear account of
what's irreducible), with before/after medians.
