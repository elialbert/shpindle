---
id: 0173
title: Content-anchor EPUB positions (cold reopen lands 1-2 pages back)
owner: claude worker vreader-0173 (spike)
depends-on: none
branch: task/0173-content-anchor-positions
---

**Symptom (Eli 2026-12-12).** After installing 858f9b57 (#177), Eli opened an EPUB he had last read on this phone, and it opened 2 pages back. Reopening it afterwards landed correctly. This is the 0127 cold-start bug, which was never root-caused (PR #136; `logs/vreader-0127-report.md` in the factory).

**Decision (Eli 2026-12-12, "yes. keep an eye on performance tho").** Don't hunt this one timing window. Get rid of the whole class of bug. EPUB positions become a place in the *text*, and the page is worked out from the live layout at the moment it's needed. Progression (a fraction of the laid-out chapter width) is only meaningful for the layout that produced it, and that layout is the root cause.

## Design
1. **Anchor format.** The anchor is the chapter href plus a character offset of the first visible character, counted in the chapter's normalized text. Normalized text means the text nodes in document order, with whitespace runs collapsed to one space; each image/SVG/replaced element counts as one character (U+FFFC). Store ~30 characters of prefix and ~30 of suffix to verify the anchor and repair it when they don't match. Add a version field. The anchor goes in the stored locator (e.g., inside `locations.otherLocations` or a new field), so it syncs through booksync without server changes. If the server schema would have to change, say so in the report and don't change booksync.
2. **Save.** Read the anchor with our own JS. Run `caretRangeFromPoint` at the top-left of the visible column (correct for vertical-RL/RTL as well) and convert the result to an offset.
3. **Restore.** Wait for `document.fonts.ready` and for layout to settle (no resize/relayout for one frame or two). Then map the offset to a Range, find its column/page in the live layout, compute the progression from that, and call Readium `go`. Check the prefix/suffix, and fall back to a text search when they don't match. If there's no anchor (older positions, PDF, other formats), use the current locator path.
4. **Sticky anchor.** Until the user navigates, any relayout re-places the anchor's page: late fonts, settings applied late, the time-left bar, safe area or rotation.
5. **Only user intent writes positions.** Page turns, TOC/search/highlight jumps and scrubbing write positions. Layout callbacks and restores never do. Audit every save path and list each one in the report.
6. **Invariant.** In DEBUG builds, check that the anchor character is on the visible page after every restore and relayout, and log a failure loudly in the `reopen` trace category.
7. **Percentages.** If cheap, compute book percentage from chapter character counts. Optional, and only if it costs little.

## Performance (Eli: "keep an eye on performance")
- Don't add work per page turn beyond one `caretRangeFromPoint` plus offset counting. Cache per-chapter text-node prefix offsets so counting isn't O(chapter) each turn, or measure it and show it's negligible.
- Measure and report these before/after on the large-book perf fixtures and 0172's sync harness if available: page-turn latency, the time to the first correct page on reopen, and chapter-load time. No regressions beyond noise. Put the numbers in the report.

## Do
1. Red first: write a deterministic cold-reopen stress test (the 0127 harness, or 0171's reopen plan if merged). Save mid-chapter, then perturb things between save and reopen: viewport/safe area, the time-left bar, typography applied late, slow font load, rotation, and a sync-adopted position. Assert that the top-of-page text is unchanged. Also cover: a chapter with images first, an FXL/image-only book (must not regress), RTL/vertical if a fixture exists, and old positions without an anchor.
2. Implement the design, then make the stress tests green.
3. Keep the DEBUG `reopen` trace, and extend it with anchor save/restore lines.

## Acceptance
- [ ] Stress tests red before the change and green after it; the invariant holds in every scenario.
- [ ] Old saved positions still open correctly (migration/fallback test).
- [ ] Perf numbers in the report, with no regression.
- [ ] Fast green; ReaderRender (and the reopen plan from 0171, if merged) green.
- [ ] Phone check for Eli: read to the middle of a chapter, force-quit, reopen 5 times → same top line each time; change the font size and back → same top line.

## Spike first: app-side vs inside Readium (Eli 2026-12-12: "see if building it into readium itself makes it more performant")
Readium is an unforked SPM dependency (`readium/swift-toolkit`). Before building the full design, prototype the save/restore core both ways and measure:
- **App-side:** our own injected JS plus Swift glue, with Readium `go` called on a progression computed from the live layout.
- **Inside Readium:** patch a local copy of swift-toolkit's EPUB navigator (Swift plus its bundled JS) so the anchor resolves during Readium's own initial load and pagination, before first paint. Use it as a local package override for the measurement only.
Measure the time to the first correct page on cold reopen, whether there's a visible jump/flash (wrong page shown and then corrected), page-turn latency, and chapter-load time. Report the numbers, plus the upkeep cost of a fork (how much is patched, and how hard upstream merges would be).


**Eli's direction (2026-12-12): "pull in readium, fully as source code, with no intent to keep up to date with upstream… improving performance all over the place. lets see what your experiments find out."** So the upkeep of a fork is NOT a cost to weigh. Merging upstream isn't planned. The spike should therefore:
- prototype the in-Readium version as if Readium were vendored source (a local package override is fine for the spike; don't vendor it into the repo in this task);
- while inside the navigator, list the other performance opportunities you see (chapter load, pagination, JS injection/bridge round-trips, resource serving, pre-rendering of adjacent chapters), with rough expected wins, as input for a follow-up "vendor Readium + perf" task;
- note the licence (BSD-3: keep its LICENSE/notices when vendoring).
Stop after the spike with the numbers and the opportunities list. The coordinator and Eli decide whether to vendor Readium, and then 0173 is built in whichever place won.

**Also assess the bridge (Eli 2026-12-12: the Swift↔Readium bridge "as another source of bug").** Map our glue layer: `ReadiumReaderCoordinator*`, the injected JS, overlap/hit-test and position plumbing, and the workarounds for Readium behaviour. Use `git log` on those files to rank which bridge pieces have caused the most fix commits. For each piece, say whether owning Readium would let us delete it or simplify it (do it natively inside the navigator instead of working around it from outside). Put this in the report next to the perf opportunities.
