# 0173 spike: content-anchor positions, app side vs inside Readium

Date: 2026-12-12. Simulator: iPhone 17 Pro, iOS 27.2 (vreader-0173). Readium 3.9.0.
Status: spike only. Nothing here is wired into the app's reader yet.

## Recommendation

**Build 0173 inside a vendored Readium.** Both prototypes put the reader back on
the saved text every time, including the layouts where today's progression
restore misses. The in-Readium version also:

- shows no wrong page at all, because Readium keeps the spread hidden until the
  anchor is placed. The app-side version had to keep the page covered and still
  showed one wrong frame in 4 of 28 reopens;
- opens about 0.64 s sooner (median time to the first correct page: 1376 ms vs
  2013 ms). Most of that comes from replacing two fixed sleeps in Readium's
  spread load (0.2 s + 0.3 s) with "fonts ready + two frames without a layout
  change". That is a change inside Readium whichever way the anchor is built;
- makes about 600 lines of app restore and cover glue unnecessary (see "The bridge"),
  and that glue has the most reopen fixes in the history.

The app-side version is a workable fallback if vendoring is put off: same
accuracy, about +70 ms, but it keeps the cover and needs one more frame wait
before uncovering.

## What was built

| Piece | Where | Size |
|---|---|---|
| Anchor page script (shared by both prototypes) | `Shpindle/Views/Reader/ContentAnchor/content-anchor.js` | 416 lines |
| Anchor model in the locator (`locations.otherLocations["shpindleAnchor"]`, v1, bounded) | `ContentAnchor.swift` | 70 lines |
| Script behaviour tests (Fast) | `ShpindleTests/Views/Reader/ContentAnchorScriptTests.swift` | 7 tests |
| Measurement harness (skipped unless `SHPINDLE_SPIKE_0173=1`; not in Fast or CI) | `ShpindleTests/Views/Reader/ContentAnchorSpikeTests.swift` | |
| Readium patch | `docs/spikes/0173-readium-anchor.patch` (+ the same JS as `readium-anchor.js`) | 42 lines added, 11 removed, one file |
| Switch the build to the patched local copy | `scripts/spike-0173-readium.sh use|restore` | |
| Tables from the measurement lines | `scripts/spike-0173-summary.py` | |

**Anchor format (as in the task design).** The anchor is the chapter href (the
locator's), a character offset of the first visible character in the
chapter's normalized text, ±32 characters of context, the chapter's text length,
and `v: 1`. Normalized text is the text nodes in document order with whitespace
runs collapsed to one space, plus one U+FFFC per img/svg/video/audio/canvas/iframe/
object/embed/math. Elements the reader adds itself are left out: ids starting
with `readium-`, `vr-` or `shpindle-` (Readium's virtual column, the low-light
filter host) and `data-group` decoration containers.
The script keeps one index per chapter (text-node start offsets plus the joined
text), built on first use and dropped only by content mutations. Readium's and
the app's own elements don't drop it.

**Save.** `caretRangeFromPoint` at the top-left of the visible column (top-right
for RTL), mapped to the normalized offset. It is accepted only if that character
is on the visible page and the one before it is not. Otherwise a binary search
over offsets by page (about log2(chapter length) rect reads) finds it. In both
books' 60 page turns, the caret probe answered every time (60/60, no searches).

**Restore.** Wait for `document.fonts.ready` and two frames with no change in
size or scroll width. Check the prefix and suffix at the offset. If they don't
match, search for prefix+suffix nearest the old offset, then the suffix, then the
prefix. Find the character's page in the live layout, then scroll to it.
- App side: once Readium shows the spread (under the app's cover), the app
  computes the page and calls Readium `go(progression: page/pageCount)`, then
  uncovers.
- In Readium: `EPUBReflowableSpreadView.spreadDidLoad` resolves the anchor
  in place of its `sleep(0.2)` + `go` + `sleep(0.3)`, before `showSpread()`.
  `go(to: locator)` uses the anchor too when there is one (a TOC, search or
  sync jump to an anchored locator).

**Sticky anchor.** After a restore, a ResizeObserver on the root, a style
MutationObserver, window `resize` and `document.fonts` `loadingdone` put the
anchor's page back on screen. That handles late fonts, late settings, insets
and rotation. In the patch a page turn clears it, inside the same script call
as the turn's `scrollBy` (no extra round trip). The app side would have to call
`unstick()` on every navigation.

**Invariant.** `__vrAnchor.check(anchor)` returns whether the anchor's character
is on the page now on screen, and the first visible offset. The harness uses
it after every restore and every relayout. In the full build it becomes the DEBUG
`reopen` trace line.

## Measurements

Harness: a real `EPUBNavigatorViewController` in a window, without the app's
coordinator (no line-fit insets, no open probe). Each reopen records every
display frame: whether the page is visible (scroll view shown and not masked)
and which column is on screen. Save: open, turn to about 40% of the chapter,
wait for Readium's location, capture the anchor. Reopen with the layout changed,
2 repetitions per cell, three ways:

- **progression**: Readium `initialLocation` with the saved progression (what the app restores today);
- **appAnchor**: the app-side prototype;
- **readiumAnchor**: the anchor in `initialLocation`. Stock Readium ignores it (so it equals progression); the patched build resolves it.

"Anchor on page" means the saved first character is on the page shown once
things settle. "Top drift" is how many characters the saved character is below
the new top of the page: 0 means the same top line. With a different layout,
any value on the page is correct.

### Accuracy (long-chapter.epub unless noted)

| scenario (save → reopen) | progression | appAnchor | readiumAnchor (patched) | top drift, anchored |
|---|---|---|---|---|
| same layout | 2/2 | 2/2 | 2/2 | 0 |
| 34 pt shorter (time-left bar / safe area) | 2/2 | 2/2 | 2/2 | 0 |
| rotated (402×874 → 874×402) | **0/2** (drift 693, 1+ page back) | 2/2 | 2/2 | 112 |
| font 20 → 22 at open | **0/2** (drift 823) | 2/2 | 2/2 | 29 |
| font +2 applied after the reveal | 2/2, then **0/2** after relayout | 2/2, 2/2 after | 2/2, 2/2 after | 0 |
| late CSS (letter-spacing, like a late web font) | 2/2, then **0/2** after relayout | 2/2, 2/2 after | 2/2, 2/2 after | 0 |
| synced from tablet size (820×1180 → phone) | 2/2 | 2/2 | 2/2 | 359 |
| old position without an anchor | 2/2 | 2/2 (falls back) | 2/2 (falls back) | 0 |
| chapter starting with images, same / font +2 | 2/2 / 2/2 | 2/2 / 2/2 | 2/2 / 2/2 | 0 / 728 |
| RTL (mini-rtl.epub), same / font +2 | 2/2 / 2/2 | 2/2 / 2/2 | 2/2 / 2/2 | 0 / 0 |
| 400 KB chapter, same / font +2 | 2/2 / 2/2 | 2/2 / 2/2 | 2/2 / 2/2 | 0 / 518–643 |
| fixed layout (anchor not used) | opens at p3 | opens at p3 | opens at p3 | n/a |

Every anchored reopen put the saved character on the page: 28/28 in each build,
and all 4 relayouts kept it there. Progression missed 4/28 at open and lost
the place in 4/4 late relayouts. That is the 0127 class: a progression from one layout
applied to another.

### Time to the first correct page (all 28 reopens per cell, ms)

| build | path | anchor on page | median first shown | median first correct | p90 first shown | runs showing a wrong page first |
|---|---|---|---|---|---|---|
| stock Readium | progression | 24/28 | 2013 | 2013 (4 never) | 2404 | 0 |
| stock Readium | appAnchor | 28/28 | 2085 | 2085 | 2375 | 4 (1 frame each) |
| patched Readium | progression | 24/28 | 1368 | 1386 (4 never) | 1589 | 0 |
| patched Readium | appAnchor | 28/28 | 1457 | 1462 | 1635 | 4 (1 frame each) |
| patched Readium | **readiumAnchor** | **28/28** | **1376** | **1376** | **1526** | **0** |

- The app-side restore script takes 34–42 ms (settle + resolve), and the
  Readium `go` under 1 ms. Its single wrong frame is the scroll view
  catching up one frame after the JS scroll. Fixing it means another wait in the
  app before uncovering: more of the same glue.
- The patched build is about 640 ms faster for every path. That is the two fixed
  sleeps replaced with a settle, not the anchor. It applies to every chapter
  load that isn't at the chapter start, including TOC/search/link jumps into
  another chapter.
- For scale: the app's full open today (docs/perf/reading-profile.md, same
  simulator class) takes 2.7–3.2 s from navigator to first location, and the
  open probe and cover add about 120 ms more before the reveal. This harness leaves those
  out, so the absolute numbers are lower than the app's. The differences between
  paths are what carry over.

### Page turn, save and chapter-load cost

| | long-chapter (~100 KB) | 400 KB chapter |
|---|---|---|
| capture round trip from Swift, median / p95 | 0.2 / 1.5–1.8 ms | 0.2–0.4 / 0.3–6.1 ms |
| capture inside JS | < 1 ms (timer resolution) | < 1 ms |
| index build, once per chapter | ≤ 1 ms | 2–9 ms |
| caret fast path hits | 30/30 | 30/30 |

- Page turn (`goForward`, non-animated) is unchanged by the anchor: 0.1 ms median
  for the call in every build. The turn's visible latency is outside this harness.
  The app's turn pipeline (PageTurnDriver) is ~220 ms handler → settle and doesn't
  change, and the capture adds about 0.2 ms to it.
- Chapter load from the chapter start, median ms to first shown frame:
  stock 1580 (no anchor script) / 1460 (with); patched 1419 / 1395
  (long-chapter); 400 KB chapter: stock 1721 / 1446, patched 1487 / 1441. Three
  runs each and the first run is cold, so the script's cost is lost in noise.
  The index is built lazily on first capture, not at load.

Caveats: simulator only; n = 2 per scenario cell; the harness leaves out the app's
line-fit insets; the patch replaces Readium's sleeps for all loads, and the
0.3 s guard was written for slow devices, so it needs a phone check;
unsized images that load after the settle move the layout after the reveal (the
sticky anchor keeps the page, but it could show as a jump).

## Readium performance opportunities (input for a "vendor Readium + perf" task)

Rough expected wins. "Measured" means measured in this spike; the rest are
estimates from reading the code and the 0170s perf profile.

| # | Where | What | Expected win |
|---|---|---|---|
| 1 | `EPUBReflowableSpreadView.spreadDidLoad` | Fixed `sleep(0.2)` before the initial move and `sleep(0.3)` before showing when not at the start. Replace with fonts-ready + two stable frames. | **Measured −640 ms** median to first page on reopen; the same on cross-chapter jumps. |
| 2 | `EPUBReflowableSpreadView.setNeedsNotifyPagesDidChange` + `updateCurrentLocation` | The location reaches the delegate 0.3 s after the scroll ends (a `perform(afterDelay: 0.3)` debounce), then up to 0.1 s of polling while not idle. A turn the navigator made itself can notify at once. | ~300–400 ms sooner location (saving, ink, bars). It removes the reason for the app's post-turn page probes. |
| 3 | `PaginationView` non-animated move | A fixed 0.1 s sleep before removing the snapshot ("visual glitches"). Replace with a frame-ready event (one `requestAnimationFrame` round trip). | Up to 100 ms per chapter-edge turn (reading-profile item 6). |
| 4 | Positions on open (`loadPositionsByReadingOrder`) | Computed on every open. Cache per book fingerprint (the app already keys books by it). | Profile item 1: target 300–800 ms of the ~3 s navigator → first location. Needs a device trace. |
| 5 | Preloading | Defaults preload 6 positions ahead and 2 behind, each a WebContent document plus the 96 KB `readium-reflowable.js`, loaded right behind the current spread. Load neighbours once the current page is shown, or idle-scheduled. | Less contention during open. Estimate 100–300 ms on device; unmeasured. |
| 6 | ReadiumCSS injection | Swift string-rewrites every HTML resource to inject ~53 KB of ReadiumCSS links/properties (`injectReadiumCSS`). Use a WKUserStyleSheet/user script once per web view instead. | Tens of ms per large chapter; also less resource-cache memory. |
| 7 | JS bridge | Every `evaluateScript` awaits `spreadLoaded` and passes JSON built as strings. Readium already observes layout (ResizeObserver → `onViewportWidthChanged`). The app adds a second observer bridge per spread (`ReaderBridge`) and pull probes (line fit, page metrics, every 100 ms during restore). Merge them into Readium's message channel with page metrics on every progression message. | Removes the app's pull round trips (a few ms each, many per open) and their timeout handling. |
| 8 | `snapOffset` / `snapCurrentPosition` | Snaps with a cached `viewportWidth` that is only refreshed in the next animation frame after a body resize. A snap or scroll between the resize and that frame uses the old width. | Correctness: a likely contributor to "one page off" after insets change. Not proven. |
| 9 | Decorations on spread load | Templates registered and each group applied in separate `evaluateScript` calls per spread load. Batch them into one. | A few round trips per chapter load. Fewer highlight-flash windows. |
| 10 | Adjacent-chapter pre-render | Preloaded neighbours are loaded but laid out under whatever settings were current. Apply typography to neighbours before they are shown and resolve their entry page (start/end) in the same settle. | Smoother chapter-edge turns; no relayout on arrival. |

Licence: Readium swift-toolkit is BSD-3-Clause. Vendoring must keep its
LICENSE file and the copyright notices in its sources. THIRD_PARTY_NOTICES.md
already lists it and should name the vendored copy.

Fork upkeep for this patch: one Swift file (42 added / 11 removed lines) plus
one script file that the app-side version needs anyway. Per Eli's direction
there are no upstream merges to weigh.

## The bridge: our glue around Readium

Fix history from `git log --follow` on each file (rebrand renames followed).
"Fix-like" commits mention fix/bug/regress/review/race/stale/flake in the subject.
114 distinct commits touch these files; 35 are fix-like.

| Bridge piece | Files (lines) | Commits / fix-like | What it works around | Owning Readium |
|---|---|---|---|---|
| Open/reopen restore, cover, reveal fallback, width-change restore, reopen diagnostics | `+Restore` (393), `+OpenRestore` (185), `ReadiumRestoreCheck` (27), `+ReopenDiagnostics` (141), cover parts of `ReadiumReaderCoordinator` | 0047, 0050, 0056, 0058, #67, 0084, 0109, 0127/#136, 0139: about 9 tasks; the most reopen/position fixes of any area (9 fix-like of 20) | Readium applies `initialLocation` as a progression before the app's layout exists, shows the page on its own timer, and reports loading-time locations | **Delete.** Anchor restore before `showSpread()` plus the sticky anchor replace the cover, the probes, the slow-path loop and the width-change restore. Keep the DEBUG invariant line. |
| Line fit (whole-line insets) | `+LineFit` (470), `LineFitRefitGate`, `ReaderLineFitMemory` | 0007, 0081, 0084, 0139, 0149 (15 of 19 fix-like by file) | Insets can only be set from outside after measuring the page by script pulls, so every open and relayout refits after the fact | **Simplify.** Compute the inset inside the navigator's own `spreadViewContentInset` from the line height before first layout. No pulls, no remembered fits keyed by typography. |
| Push bridge (layout messages) | `ReaderBridge` (163), `ReaderBridgeRuntime` (172), `+Bridge` (56) | 0069 and follow-ups | Readium doesn't tell the app about relayouts or pagination | **Delete.** Readium's progression/spread messages carry page metrics. |
| Script timeouts / unanswered scripts | `+Script` (81) | 5 of 6 fix-like | Probes racing Readium's spread replacement | **Delete** with the probes. |
| Page-turn driver and post-turn probes | `PageTurnDriver` (277), ink pagination probes | 0053, 0060 and turn-perf tasks | No frame-ready signal; page metrics pulled after each turn | **Simplify.** The navigator reports the turned page and a frame-ready event (opportunities 2 and 3). |
| Highlights: decoration adapter, overlap/hit-test, teammates | `ReadiumDecorationHighlightAdapter*` (~980), `+DecorationProbe` (49) | 10 of 29 fix-like in the highlight/selection area | Hit-testing overlapping decorations from outside, waiting for groups to mount | **Simplify.** Readium's decorator already hit-tests (`decorationActivated` with rect). Extend it for overlaps, and have it signal when groups are mounted. |
| Selection popover | `SelectionPopoverPresenter` (495, 14 of 15 fix-like) | | UIKit menu placement over a web view | **Mostly keep.** It's UIKit work; a native selection-rect event would trim it. |
| Transparency, low light, selection style, heading-align CSS | `+Transparency` (176), `+LowLight`, `EPUBLowLightInjector` (218), `+SelectionStyle` | 5 of 11 fix-like (theme/CSS) | CSS injected by user scripts and localStorage gates | **Simplify.** Become ReadiumCSS user properties in the vendored CSS. |
| Read-aloud follow, image viewer, link history | `+ReadAloud*`, `+ImageViewer`, `ReadiumLinkHistory` | few fixes | App features | **Keep.** |
| Host/representable/SwiftUI | `ReadiumEPUBHost*`, `ReadiumNavigatorRepresentable` | the largest commit counts, mostly feature work and SwiftUI state | Not Readium behaviour | **Keep.** |

The largest bug source tied to Readium itself is the restore/line-fit/cover
chain: about 1,550 lines across `+Restore`, `+OpenRestore`, `+LineFit`, `+Script`, `ReadiumRestoreCheck` and the
bridge, about a dozen tasks, and the open 0127 bug. Owning the navigator removes most of it.

## Not done here (for the full 0173 build)

- Wiring the anchor into the app's save path, the "only user intent writes"
  audit, the DEBUG `reopen` trace lines, the percentage option.
- Sync: the anchor is inside `locations`. `ShpindexPositionLocator.normalize`
  passes unknown `locations` keys through, and the local envelope stores the full
  Readium locator JSON (no SwiftData change). Whether the Shpindex server keeps
  unknown `locations` keys can't be seen from this repo (no booksync spec here). Check it before relying on
  cross-device anchors. Without it, sync falls back to the progression path.
- Native drags should call `unstick()` in the patch (`scrollViewWillBeginDragging`); the spike harness only turns with `goForward`.
- Vertical writing in scroll mode is coded but not measured (no vertical paginated fixture).

## Reproduce

```sh
export TEST_UDID=<your sim> DERIVED_DATA=.derived
# stock Readium
TEST_RUNNER_SHPINDLE_SPIKE_0173=1 TEST_RUNNER_SHPINDLE_SPIKE_0173_OUT=$PWD/.derived/spike/stock.jsonl \
  guirun buildq scripts/run-tests.sh --only ShpindleTests/ContentAnchorSpikeTests
# patched Readium (own derived data), then back
scripts/spike-0173-readium.sh use
DERIVED_DATA=.derived/patched TEST_RUNNER_SHPINDLE_SPIKE_0173=1 \
  TEST_RUNNER_SHPINDLE_SPIKE_0173_OUT=$PWD/.derived/spike/patched.jsonl \
  guirun buildq scripts/run-tests.sh --only ShpindleTests/ContentAnchorSpikeTests
scripts/spike-0173-readium.sh restore
scripts/spike-0173-summary.py .derived/spike/stock.jsonl .derived/spike/patched.jsonl
```

The raw lines from this run are in `docs/spikes/0173-data/`.
