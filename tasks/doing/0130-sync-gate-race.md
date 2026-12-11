---
id: 0130
title: Manual-intent sync gate misses a pass scheduled before activePass is set
owner: claude-sonnet (worker vreader-0130)
depends-on:
branch: task/0130-sync-gate-race
---

# 0130 — Sync gate race in ShpindexDeviceLibrary (#132 follow-up)

Codex review of #132 (0125) found this, and it was deferred under the round cap:
- The manual-intent sync gate (e.g. Remove download must not be undone by a sync pass already in flight) misses a pass scheduled by `requestReconcile()` before `activePass` is set (around ShpindexDeviceLibrary.swift:248). A pass can still start after the user's action and undo it.
- The in-flight POST test (ShpindexDeviceLibraryTests.swift:~415) never actually has a POST in flight, so it doesn't cover the race.

## Required
1. Close the window: treat a scheduled-but-not-started pass as pending for the gate, or re-check manual intents when the pass starts.
2. Fix the test so a POST really is in flight when the manual action happens (for example a stub transport that suspends until it is released). Add a test for the scheduled-not-yet-active case.
3. Keep the change small and limited to the sync gate.

## Phone check
Remove download on a book, then immediately pull to refresh or background and foreground the app: the book stays removed and doesn't re-download.
