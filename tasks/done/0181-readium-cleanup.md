---
id: 0181
title: Readium-in-app cleanup audit (bugs, inefficiencies, code cleanliness)
owner: claude worker vreader-0181 (mini)
depends-on: 0173, 0177, 0178, 0179, 0180
branch: task/0181-readium-cleanup
---

# 0181 — Readium-in-app cleanup audit

## Why
Readium is now our own source (#182 vendored 3.9.0; #184/0173 content anchors and settle; 0177–0179 perf work). That landed fast across several PRs. Eli (2026-12-12): "runs cleanup on the recent work moving readium into the app. look for any bugs we missed, inefficiencies, or any code cleanliness issues. result should be fixes and a report that could generate new tasks for inefficiencies discovered."

## Scope
`Readium/` (incl. `SHPINDLE.md` edit log, hand-written JS like `readium-anchor.js`, bundles built by `scripts/readium-js-build.sh`) and the app glue that talks to it (ReadiumEPUBHost*, +Restore.swift, bridge/probe code, position save/restore/sync of locators).

## Do
1. **Bugs:** read the merged diffs of #182, #184 and 0177–0179 against the code as it is now. Look for: missed unstick paths, races between settle/sticky anchor and Readium's own snaps, cancellation/leaks (observers, tasks, WKScriptMessage handlers, retain cycles), main-thread assumptions, error paths that silently drop a position, old-position fallback edge cases, PDF/fixed-layout paths accidentally affected. Each real bug: failing test first, then the fix.
2. **Dead code / cleanliness:** remove Readium modules, adapters, resources and app glue we no longer use (LCP, OPDS, audiobook, unused navigators/streamers, unused JS) if nothing references them; delete app-side shims made redundant by owning Readium; make sure every Shpindle edit is listed in `Readium/SHPINDLE.md`; consistent naming; no leftover DEBUG-only noise in release paths; build warnings in Readium/ down to zero or justified.
3. **Inefficiencies:** measure, don't guess. Use `scripts/perf-run.sh` and Instruments-style signposts where useful. Fix the cheap ones in place (each with before/after numbers). Larger ones go in the report, not the code.
4. Keep behaviour identical except for bugs you fix; no feature changes.

## Report (`.task-report.md`, standard sections plus)
- **Bugs fixed** (with test names), **cleanups done** (lines removed, modules dropped, build-time/app-size change).
- **Follow-up candidates:** one entry per inefficiency or larger cleanup not done here, each written so the coordinator can turn it straight into a task file: title, why (measured cost), where (files), proposed fix, estimated win, risk, Opus or Sonnet.

## Acceptance
- Fast green; deploy-gate (ReaderRender + ReaderIntegration) green on the iPhone 17 Pro sim.
- perf-run.sh main vs branch shows no regression on opens/turns/jumps.
- Report has the follow-up candidates section (may be empty only if nothing was found, with reasons).
- Phone check: open/reopen several EPUBs and a PDF, font change, rotate, highlight + note; nothing visibly different except fixed bugs.
