---
id: 0199
title: Readium restore edge cases (unplaceable anchor fallback; restore left running after the 10 s reveal)
owner:
branch: task/0199-restore-edge-cases
depends-on: 0181
difficulty: Opus (Readium spread/restore timing)
---

# 0199 — Two Readium restore edge cases from the 0181 audit

## Why
0181 audit follow-ups F6 and F8 (logs/vreader-0181-report.md). Both found by reading; reachability not confirmed. Reproduce first; if a case cannot be reached, document why and drop it.

### A. Anchored locator whose anchor cannot be placed (F6)
In `EPUBReflowableSpreadView.spreadDidLoad`, the post-move settle and the `current()` stick only run when the locator has *no* anchor (`anchor(for:) == nil`). If it has one but `restore(anchor:)` fails (nothing draws at or after the offset, or a JS error), `go(to:)` falls back to the progression: the spread is shown at once and that page is not held through the line fit.
- Where: `Readium/Sources/Navigator/EPUB/EPUBReflowableSpreadView.swift` (`spreadDidLoad`, `go(to locator:)`).
- Fix: have `go(to locator:)` report whether the anchor was placed; run the progression path's settle + stick when it was not.
- Test: an anchor past a `display:none` tail in `ContentAnchorScriptTests` (or a spread-level test).

### B. After the 10 s reveal fallback, a Readium-initiated move can be reverted (F8)
`revealFromFallback` uncovers the page but leaves `restoreTarget`/`restoreTask` running. A move that doesn't go through the app's turn/jump paths (which call `abandonRestore()`) would be dropped, and a progression-only retry loop could `go(to: target)` back.
- Where: `Shpindle/Views/Reader/ReadiumReaderCoordinator+Restore.swift` (`revealFromFallback`, `restoreAfterLineFit`).
- Fix: end or abandon the restore when the fallback reveals the page, or stop the retry loop once revealed.

## Acceptance
- [ ] A regression test per reachable case, red before the fix.
- [ ] Readium edits logged in `Readium/SHPINDLE.md`.
- [ ] Fast + ReaderIntegration + ReaderRender green.
