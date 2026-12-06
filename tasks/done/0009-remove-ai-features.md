---
id: 0009
title: Remove all AI features
owner: agy (coordinator t1b)
depends-on: PR #2 (fork setup)
branch: task/0009-remove-ai-features
---

# 0009 — Remove all AI features

The owner's decision (2026-12-05): VReader will never run AI itself. Agents
run elsewhere and talk to the booksync server. Remove every AI feature and
delete the code. Nothing stays behind a flag, and nothing needs migrating
except that stored AI settings and keys must be safely ignored or deleted.

## Scope

- All AI UI: the AI button(s), assistant sheets, summaries (including
  bilingual), translation features that call an LLM, AI settings, API-key
  entry.
- `vreader/Services/AI/**`, AI view models and views, and AI tools such as
  library search adapters for the assistant.
- Keychain items and settings for AI providers: delete them on first launch
  after the upgrade, or stop reading them, whichever is simpler and safe.
- The tests for all of the above.
- Network entitlements and plain-HTTP exceptions that existed only for AI
  providers.

Keep anything non-AI that the AI code happened to use: shared helpers move
or stay. If a feature is half AI, half not (e.g. translation), remove the AI
half and note it in the report.

## Done when

`git grep -iE 'openai|anthropic|AIAssistant'` finds nothing in the app or test
targets (except this task file and the changelog), the app builds, the full
unit test suite passes via `scripts/run-tests.sh`, and no AI entry point is
visible in the simulator (screenshots of the reader toolbar, library and
settings).
