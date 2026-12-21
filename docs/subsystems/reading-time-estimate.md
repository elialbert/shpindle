# Reading-time estimate ("time left in book")

Task 0243 rebuilt the estimator behind the reader's "2h 10m left" readout. This page covers how
it worked before, how it fails, how candidates were scored offline, and the design that shipped.

Code: `Shpindle/Services/ReadingSpeedEstimator.swift` (estimator, display, formatter),
`ReadingSpeedStore.swift` (UserDefaults), `ReadingSpeedTracker.swift` (reader glue, `TimeLeft`
log). Harness: `ShpindleTests/Services/ReadingTimeReplay.swift`, `scripts/reading-eval.sh`.

## Before 0243 (tasks 0108, 0114, 0120)

- **Input.** `ReadiumEPUBHost` calls `turnStarted`/`turnEnded` around page turns and
  `relocated(progress:)` on every location change. A relocation within 1.5 s of a successful turn
  is a page turn; anything else (TOC, link, slider, search, position offer, opening page) is a
  jump. Backgrounding calls `interrupt()`. Book length is Readium positions × 1 024 chars.
- **Sample.** A forward turn of at most 8 000 chars, 2…180 s after the previous page, gives
  `chars / minutes`; 50…15 000 cpm is plausible.
- **Speed.** One EWMA (α 0.2) in linear cpm. Stored per book; a new book is seeded from one
  global value, which each session blends 10 % toward the book's latest speed (0114).
- **Display.** "Estimating pace…" until 2 samples; after that the figure refreshes every second
  accepted sample (0120). Jumps update it at once.

### Failure modes

1. **Jumpy.** With α 0.2 one slow page moves the speed 20 % of its error. A 6-hour figure moves
   by an hour, and the refresh-every-2 rule makes it move in steps, up as often as down. On the
   replay the old figure **rose on 15-24 % of forward page turns** and changed label on 35-44 %.
2. **Biased fast.** The mean of speeds (cpm) is above total chars / total time whenever pages
   vary (Jensen). Combined with skims that pass the 2 s gate, it predicts roughly 10-30 % less
   time than reading took on the replay (bias column below, a log ratio of -0.10 to -0.34).
3. **One global speed carries over badly.** A new book starts at the global value, then its own
   EWMA takes over completely after a few pages: no shrinkage, so the first pages of a book
   decide everything. The global value itself is a chain of 10 % blends of book values.
4. **Fixed 180 s idle cut.** Too loose for a fast reader (a 150 s stare at a 15 s page counts as
   reading) and too tight for dense pages or big fonts on a slow reader (every 4-minute page is
   dropped).
5. **No recency control.** `samples` caps at 1 000 but EWMA α is fixed, so "evidence" never
   changes how fast it moves.

## Offline evaluation

`ReadingTimeReplay` replays a session export (`book, started_at, duration_s,
start_progression, end_progression, pages`) through a pace model in time order, from a cold
start, exactly as the tracker drives it: open (not a turn), N page turns, close (`interrupt`).

- **Page times.** The export has session totals only, so each session's duration is split over
  `round(pages)` turns plus half a page of tail, three ways: `even`, `jitter` (log-normal σ 0.35)
  and `outliers` (jitter plus 4 % idle pages ×6 and 4 % skims ×0.1). Same seed for every model.
- **Units.** Pages are taken as 1 500 chars; book length is the book's pages per unit of
  progression from its own sessions. Only absolute gates (8 000 chars, 50…15 000 cpm) depend on
  that scale.
- **Error** (median absolute % error), predicted from the pace before each session:
  - *session*: that session's duration from its pages;
  - *next 20 pp*: the time to read the next ≥ 20 pages of that book (summed sessions);
  - *rest of record*: time left to the furthest point the record reaches in that book, against
    the summed durations (only where ≥ 30 min remain). This is the readout's own question,
    truncated to what the data can check.
  All models are scored on the sessions every model could predict.
- **Jumpiness**, per forward page turn: how often the shown label changes, how often it rises
  (an honest countdown never rises while you read on), and |Δshown + page time| (how far the
  figure moved beyond counting down by the page just read), median and p90.

Run it: `scripts/reading-eval.sh` (synthetic fixture), `scripts/reading-eval.sh <export.csv>`,
`--grid` for the parameter sweep. It compiles the production estimator with swiftc in ~2 s.

### Scores on Eli's sessions

151 sessions over two books (one week, December 2026). The export is kept out of git
(`.eval/reading-sessions.csv`); only these aggregates are recorded. Lower is better everywhere;
bias is the median log(predicted / actual) per session (negative = says less time than it took).

**`outliers` page times** (closest to real reading):

| model | session | next 20 pp | rest of record | bias | label changes /100 | rises /100 | turn jump s (p50/p90) |
|---|---|---|---|---|---|---|---|
| legacy EWMA (0108) | 31.6% | 32.3% | 30.6% | -0.34 | 42.2 | 22.9 | 60/3252 |
| **new (0243 standard)** | **18.6%** | **14.1%** | **12.8%** | **-0.09** | **23.0** | **1.2** | **54/175** |
| − no shrinkage (book ?? global) | 17.3% | 12.6% | 16.5% | -0.06 | 25.4 | 1.1 | 57/209 |
| − no Huber clip | 19.3% | 13.9% | 14.1% | -0.10 | 24.2 | 1.2 | 55/183 |
| − fixed 180 s idle cut | 18.4% | 13.2% | 12.5% | -0.09 | 23.2 | 1.1 | 55/179 |
| − no rise hold | 18.6% | 14.1% | 12.8% | -0.09 | 44.2 | 15.2 | 108/340 |
| − no mean-time correction | 23.8% | 21.7% | 17.6% | -0.23 | 15.5 | 0.3 | 45/128 |
| − strong prior (40 pages) | 18.7% | 15.7% | 12.7% | -0.10 | 21.4 | 1.1 | 52/167 |
| − whole-book mean (no forgetting) | 22.0% | 14.5% | 9.6% | -0.06 | 22.2 | 1.0 | 51/179 |
| − short window (book 20, global 60) | 20.1% | 18.0% | 18.3% | -0.13 | 38.1 | 4.5 | 73/482 |

**`jitter` page times:**

| model | session | next 20 pp | rest of record | bias | label changes /100 | rises /100 | turn jump s (p50/p90) |
|---|---|---|---|---|---|---|---|
| legacy EWMA (0108) | 25.9% | 26.1% | 24.7% | -0.22 | 43.9 | 23.8 | 61/3437 |
| **new (0243 standard)** | **20.9%** | **12.9%** | **11.8%** | **-0.02** | **19.0** | **0.3** | **51/126** |

**`even` page times:**

| model | session | next 20 pp | rest of record | bias | label changes /100 | rises /100 | turn jump s (p50/p90) |
|---|---|---|---|---|---|---|---|
| legacy EWMA (0108) | 23.1% | 19.8% | 23.1% | -0.10 | 34.8 | 14.6 | 43/1721 |
| **new (0243 standard)** | **19.2%** | **13.4%** | **10.9%** | **-0.04** | **17.2** | **0.2** | **37/68** |

The full ablation tables for `jitter` and `even` read the same way; rerun the script to see them.

What the scores say:

- The new estimator beats the legacy one on every error and every jumpiness column in all three
  page-time modes. Rest-of-record error drops from 23-31 % to 11-13 %, rises from 15-24 to
  0.2-1.2 per 100 turns, and the p90 per-turn jump from about 30-60 minutes to 1-3 minutes.
- **Mean-time correction** gives the largest accuracy gain once pages vary (outliers: 17.6 → 12.8 %
  rest of record, bias -0.23 → -0.09).
- **Shrinkage** costs 0.3-1.8 points on the single-session error but gains 2-4 points on rest of
  record and steadies the figure. The readout answers the rest-of-record question, so it stays.
- **Rise hold** changes no error but halves label changes and turns rises from 5-15 to ~1 per 100
  turns.
- **Huber clip** is mixed on error (within ±1 point either way across modes) and slightly
  steadier (fewer label changes, smaller p90 jump). It stays for what the export cannot show:
  a single flicked or stared-at page inside a session (unit tests pin that it barely moves).
- **Window.** Forgetting nothing scores best on rest of record (Eli's pace is steady over one
  week) but worse on the session and next-20-page errors. A 20-page window is clearly worse. 120
  (book) / 360 (global) is the compromise; a sweep of 720 combinations put the chosen tuning
  at 1.35 summed error against 1.31 for the best (worst 1.83). The best used a 40-page prior;
  20 was kept because Eli's two books are read at almost the same chars/min, and a book that
  really differs should get to its own pace sooner than this data can reward.
- **Adaptive idle cut** is neutral on this data: within ±1 point, slightly worse in `outliers`
  where the injected idle pages are 6× (both cuts catch them). It stays for the structural
  cases the fixed cut gets wrong (fast readers, dense pages / large fonts), which unit tests
  pin; the export cannot show them because it has no per-page times.

Caveats: two books, one week, one reader; per-page times are synthesised. The harness is built
to rerun on a longer export (and on per-page telemetry once it exists) without code changes.

## Design (0243)

**Paces.** Two paces in log(chars/min): the reader's *global* pace and the *book's* pace. Each is
`(charsPerMinute, samples, spread)`; `spread` is the mean |log residual|.

- Update with a page's log speed `s`: residual `r = s − μ`, clipped to ±1.5 spreads (Huber);
  `μ += clip(r) / n` with `n = min(samples + 1, window)`: a running mean until the window, then
  an EWMA of weight 1/window. Windows: book 120 pages, global 360. The spread follows
  min(|r|, 3·spread) with the default (0.3) worth 4 pages, up to an EWMA of 30.
- A book's first page starts from the blended pace (clipped), not from the raw page.

**Shrinkage.** The figure's pace is `(k·μ_global + n·μ_book) / (k + n)` with k = 20 pages (fewer
if the global pace has fewer samples). A new book shows the reader's pace at once and is about
half its own after 20 pages and 86 % after 120.

**Mean-time correction.** Time is chars divided by the harmonic, not the geometric, mean speed.
For log-normal pages that is `exp(μ − σ²/2)`, with σ ≈ 1.25 × spread (book spread from 10 pages,
else global).

**Gates.** Unchanged: forward turns only, ≤ 8 000 chars, ≥ 2 s, 50…15 000 cpm, jumps and
background re-anchor. The idle cut becomes 4 × the expected time for the page's characters,
bounded to 60…600 s, once a trusted pace exists (180 s before that).

**Display.** `TimeLeftDisplay` shows every drop at once and holds a rise while reading forward
until it exceeds both 2 minutes and 5 %; jumps and opening show the new figure straight away.
From 90 minutes up the label moves in 5-minute steps ("6h 40m left"), below that in minutes.
Still two samples (or a stored pace) before the first figure.

**Cost.** Per page turn: one `observe` (a few logs/exps), two 3-field updates, one small JSON
write to UserDefaults per pace (two keys, as before), one string format. No lists, no history:
state is 6 numbers plus the anchor; storage is two ~70-byte values per book.

**Migration.** Same UserDefaults keys and JSON shape; `spread` is optional. Values written by
0108-0120 load unchanged (spread → default 0.3, samples capped at the window), so history is
kept and the next page writes the new shape. The old 0114 session blend of the global value is
gone: the global pace is now a robust average of every page over a 360-page window.

**Telemetry.** Each relocation logs one `TimeLeft` line (DEBUG builds):

```
sample accepted reason=sampled turn=true landing=0.31s after turn progress=0.41234
page=38.2s/1024ch/1608cpm/cut160s book=1584/57/0.21 global=1622/360/0.24 speed=1540
shownSeconds=21420 samples=360
```

`page` = seconds / chars / page speed / idle cut; `book`/`global` = cpm / samples / spread.

## Follow-ups

- **Time left in chapter.** Needs the chapter's end progression at each relocation (the page map
  or the TOC's next href → positions). The status row already holds page, chapter title,
  teammates, time left and the pages readout; a second figure does not fit without a layout
  change, so it was left out.
- **Per-page telemetry export.** The `TimeLeft` lines give per-page times; exporting them would
  let the harness score idle cuts and outlier rules on real pages instead of synthesised ones.
- **Session-level cross-check.** Shpindex reading sessions could seed the global pace on a new
  device; not done (sync is out of scope here).
