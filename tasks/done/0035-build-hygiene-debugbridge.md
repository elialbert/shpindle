---
id: 0035
title: Build hygiene and DebugBridge slim-down
owner: claude
depends-on: 0028
branch: task/0035-build-hygiene-debugbridge
---

# 0035 — Build hygiene and DebugBridge slim-down

Audit 2026-12-06 moves 11 + 12 (Eli approved all cuts).

## Scope
1. Build hygiene:
   - Make the DebugBridge postCompile plist-injection step and the
     DebugFixtures rsync input/output-tracked (or replace the plist step with
     INFOPLIST_KEY_ settings or a Debug-only Info.plist), so a no-op
     incremental build really is a no-op.
   - Drop the bundled Inter fonts in favour of the system font, if they are
     only UI chrome. Do not change the reading fonts the reader offers.
   - Run one `-warn-long-expression-type-checking=200` pass and fix the worst
     few expressions (no behaviour change). Don't leave the flag on.
2. DebugBridge slim-down: keep only what the factory and agents use:
   the commands called by `scripts/verify-*` and `scripts/run-tests.sh`, and
   the ones agents use for simulator checks (open a book, go to a locator,
   screenshot or state dump, and whatever AGENTS.md documents). Delete the
   rest with their tests. Cut `RealDebugBridgeContextTests` and
   `DebugCommandTests` down to the kept commands.
3. Keep DebugBridge Debug-only. Don't touch release behaviour.
4. Don't touch backup/WebDAV, book sources, OPDS, stats, TTS or Settings
   (other open tasks remove those).

## Acceptance
- Build succeeds; Fast test plan green (except failures that also fail on
  unmodified origin/main; list them).
- A second `xcodebuild build` right after a build does no script phases
  (show the log lines).
- Every scripts/verify-* script that uses DebugBridge still works, or the
  report says why it can't run on a simulator.
- Report: commands kept/removed, lines removed, build-time before/after for a
  no-op incremental build.
