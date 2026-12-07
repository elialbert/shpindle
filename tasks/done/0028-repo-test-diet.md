---
id: 0028
title: Repo and test diet (audit tasks 1-3)
owner: agy (Gemini 4 Neon)
depends-on:
branch: task/0028-repo-test-diet
---

# 0028 — Repo and test diet

From the 2026-12-06 audit (owner approved all cuts). Three parts, one PR.

## 1. Repo diet (no app behaviour change)
Delete `dev-docs/verification/artifacts`, `archive/`, `android/`, `spikes/`,
the obsolete scripts in `scripts/` (and their `scripts/__tests__`),
`docs/features.md`, `docs/bugs.md`, `.cc-suite.md`, and the in-repo
`.claude/`, `.codex/`, `.gemini/` dirs. KEEP every script that the build,
tests, CI, `run-tests.sh`, worktree setup, `verify-*-debugbridge*` or
`deploy`/install flows call (grep the project file, workflows and the
remaining scripts before deleting). Keep `contracts/` if any test reads it.
Trim README.md to one screen. Don't rewrite git history.

## 2. AGENTS.md + test plans + CI
Replace AGENTS.md with the ~37-line outline in the audit (section 6).
Keep CLAUDE.md/GEMINI.md as one-line pointers. Add `Fast` (unit tests minus
DebugBridge, source-grep and known-flaky tests), `All`, and a rebuilt
`Verification` test plan. CI runs `Fast` with a pinned Xcode.

## 3. Delete source-grep tests
Delete the ~34 test files that read Swift/JS source as text to assert on it.
Replace with a behavioural test only where the guarded behaviour matters
(reader chrome buttons, engine dispatch). Quarantine (exclude from Fast)
`test_seed_miniAzw3`, `EPUBWebViewBridgeLangJSTests` and
`Feature72CloudTTSIntegrationTests.cloudTTS_drivesReadAloudThroughTheRealStack`.

## Done when
App builds; `Fast` and `All` pass locally (or pre-existing failures are
listed); CI workflow runs Fast; checkout size before/after reported.
