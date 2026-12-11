---
id: 0140
title: Library/device-library race fixes (#132, #135 deferred P2s)
owner: claude-sonnet (worker vreader-0140)
depends-on:
branch: task/0140-library-race-fixes
---

# 0140 — Library and device-library race fixes

Two narrow races that reviewers deferred. Neither loses data, but both can leave the library in the wrong state. Fix both with regression tests that actually exercise the race.

## 1. Importer double-tap window (#135 deferred P2)
`LibraryViewModel.swift` (~line 258): the importer sets `.local` and posts `.bookDidImport` *before* verify and link finish. A repeat tap in that window bypasses the `downloadingKeys` guard. If linking then fails, the rollback skips the open book and leaves it `.local`. The Shpindex sheet's readable-copy shortcut needs the same guard.
- Keep the key in `downloadingKeys` (or an equivalent in-flight guard) until verify and link complete, and only then mark it `.local` and post `.bookDidImport`. Alternatively, make the rollback correct for an opened book.
- Test: a repeat tap during a suspended link is a no-op, and a link failure rolls back to the non-local state.

## 2. Manual-intent sync gate race (#132 follow-up)
`ShpindexDeviceLibrary.swift` (~line 248): the manual-intent sync gate misses a pass that `requestReconcile()` scheduled before `activePass` is set.
- Close the window: mark the pass active or pending synchronously when it is scheduled, or have the gate check a scheduled-pass flag too.
- Fix the test at `ShpindexDeviceLibraryTests.swift` (~line 415) that claims to cover an in-flight POST but never has one in flight. Suspend the transport with a latch so the POST is really in flight when the intent arrives.

## Acceptance
- Both races are fixed, with deterministic tests: latches, no sleeps.
- The full unit suite is green via `guirun buildq`.
- No busy loops, stress tools or synthetic CPU load.
