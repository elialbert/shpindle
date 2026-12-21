---
id: 0243
title: Reading-time estimate deep dive: a solid, cheap time-left algorithm
owner: claude (coordinator t1b)
depends-on: []
branch: task/0243-reading-time-estimate
---

# 0243 Reading-time estimate deep dive

## Why
Eli (2026-12-20): "can you kick off a new task doing a deep dive into the reading time estimate
algorithm? i bet it can be a ton better. average of book, average per book, skipping outliers,
windowed updates, continual updates, etc. make it really solid without taxing performance."

Today (task 0108/0120): `ReadingSpeedEstimator` keeps one EWMA (alpha 0.2) of characters per
minute from forward page turns 2…180 s apart, with hard clamps, and `ReadingSpeedStore` persists
one speed. `ReadingSpeedTracker` feeds it; `TimeLeft` logs and `ReaderBottomChrome` show it.
Known weaknesses to check: a single global speed (books and fonts differ), a fixed 180 s idle
cut, EWMA jumpiness from one slow/fast page, a figure that ticks around while reading,
chapter-left vs book-left, and the cold start for a new book.

## Do
1. **Study** the current code and its telemetry (`TimeLeft` log lines in diagnostics). Write
   `docs/subsystems/reading-time-estimate.md`: how it works now, its failure modes, and the
   design you pick, with the reasons.
2. **Evaluate offline before choosing.** A fixture of Eli's own reading sessions is placed
   untracked at `.eval/reading-sessions.csv` in the worktree (columns: book, started_at,
   duration_s, start_progression, end_progression, pages). Do NOT commit it. Build a small
   replay harness (test target or script) that scores candidate estimators on it: e.g. predict
   each session's or each remaining chunk's time from data before it, report median absolute
   % error and how much the shown figure jumps. Commit the harness with a tiny synthetic fixture;
   put the real-data scores in the doc and report.
3. **Candidates** (pick by score, combine if it wins): per-book speed with a shrinkage prior
   toward the reader's global speed (so a new book starts from global and moves to its own as
   evidence builds); robust per-page samples (median / trimmed or winsorized mean, Huber,
   or log-space EWMA) instead of raw EWMA; adaptive idle cut from the reader's own page-time
   distribution instead of fixed 180 s; a time window or half-life so the estimate follows
   recent pace without jumping; speed in characters (or words) so font/size changes don't break
   it. Session-level evidence from ReadingSessions may seed or cross-check.
4. **Display stability:** the shown figure should change smoothly (hysteresis / rounding so it
   doesn't flicker minute to minute) and stay honest (count down sensibly while reading).
   Show time left in chapter too if it falls out cheaply and the chrome has room; otherwise note
   it as a follow-up.
5. **Performance:** O(1) work per page turn, no main-thread stalls, bounded storage (fixed-size
   sketches/histograms, not unbounded lists). No new work on the page-turn hot path beyond the
   existing tracker call. Migrate the stored speed so nobody loses their history.
6. Keep the existing gates (jumps, backward moves, background time) unless the eval shows a
   better rule. Add a `TimeLeft` log line with the estimator's inputs and outputs so the new
   algorithm can be checked from phone telemetry.

## Done when
- The doc exists with current behaviour, eval method, scores for old vs. candidates on Eli's
  data, and the chosen design.
- The new estimator beats the current one on the replay harness (median abs % error and
  jumpiness), reported in the report.
- Unit tests for the estimator (cold start, per-book shrinkage, outliers, idle gaps, font
  change, persistence migration) and Fast plan pass; page-turn perf unchanged.
