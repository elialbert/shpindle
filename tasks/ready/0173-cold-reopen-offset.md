---
id: 0173
title: Cold-start reopen lands 1-2 pages back (0127 still unresolved)
owner: unassigned
depends-on: none
branch: task/0173-cold-reopen-offset
---

Eli 2026-12-12: after installing 858f9b57 (#177), he opened an EPUB he had last read on this phone, and it opened 2 pages back. Reopening it afterwards landed correctly. A read-only investigation ruled out #177; nothing persisted was renamed. It points to the cold-start bug from 0127 (PR #136, closed without a root cause; `logs/vreader-0127-report.md` in the factory). Suspects 4 (relayout between save and reopen), 5 (sync-adopted position) and 6 (reveal fallback) were never ruled out.

## Do
1. Use the DEBUG `reopen` trace (`ReadiumReaderCoordinator+ReopenDiagnostics.swift`, category `reopen`). If Eli's Copy Logs from the bad open was attached to this task, read the save-vs-open lines first and name the path taken.
2. Reproduce on the simulator with a deterministic cold reopen in the 0127 harness. Save at page N, then vary what can change between save and reopen: viewport/safe area, the time-left bar, typography prefs applied late, and a sync-adopted position with an older timestamp. Tear down fully and reopen. Assert the top-of-page text is unchanged. Red first.
3. Fix the root cause. If the restore uses a coarse progression while a text quote is saved, restore by the text quote (`locations` / `text.highlight`) first.
4. If no repro is found, extend the trace so the next occurrence on the phone names the cause, and say so in the report.

## Acceptance
- [ ] Red-first cold-reopen test reproducing the offset (or a documented failure to reproduce plus the extended trace).
- [ ] Fast green; ReaderRender (and the reopen plan from 0171, if merged) green.
- [ ] Phone check: read to the middle of a chapter, force-quit, reopen 5 times, and confirm the same top line each time.
