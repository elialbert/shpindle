# dev-docs

Working notes during a feature's active development cycle.

## What lives here

| Path                     | Contents                                                              |
| ------------------------ | --------------------------------------------------------------------- |
| `dev-docs/plans/`        | Implementation plans (one file per feature or refactor).              |
| `dev-docs/designs/`      | Design notes and the design-fidelity reference.                       |
| `dev-docs/verification/` | Evidence files for acceptance runs (format: `verification/SCHEMA.md`). |
| `dev-docs/test-debt/`    | Notes on known test failures.                                         |

Many files here are historical: they describe features since removed
(WebDAV backup, TXT/Markdown reading, in-app Kindle conversion, AI, the
Android port). They are kept as records, not as a description of the
current app. For that, read `docs/architecture.md` and `AGENTS.md`.

## What does NOT live here

- **Permanent reference**: anything an outsider or future agent would
  read to understand the codebase belongs in `docs/`. Subsystem
  references (e.g. the DEBUG-only `vreader-debug://` URL scheme) live at
  `docs/subsystems/<name>.md`.
- **Live trackers**: task files live in `tasks/` (`ready/`, `doing/`,
  `done/`); `docs/tasks.md` is the frozen early log.

## Plan files

1. Name them `YYYYMMDD-<slug>.md` so chronological order is obvious.
2. Update the plan as decisions evolve; don't write a follow-up file for
   the same work.
3. When the work ships or is dropped, delete the plan in the same PR (or
   a cleanup PR). Git history keeps it.

## See also

- `docs/architecture.md`: canonical architecture reference (read first).
- `docs/subsystems/`: subsystem references (DebugBridge, etc.).
