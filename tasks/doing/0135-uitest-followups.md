---
id: 0135
title: UI-test follow-ups: chrome-audit hitRegion exemption + real-HTML teammate-quote test
owner: claude-sonnet (coordinator t1b)
depends-on:
branch: task/0135-uitest-followups
---

# 0135 — UI-test follow-ups: chrome-audit hitRegion exemption + real-HTML teammate-quote test

Owner: Sonnet. Test-only (plus tiny accessibility tweaks if a test exposes a real gap). Small PR.

## 1. Narrow the `testReaderChromeAudit` hitRegion exemption (from #129 / 0121)
`testReaderChromeAudit` (added in task 0071) still exempts `readerProgressLabel` and
`readerMetricsReadout` from the hitRegion check. The progress label becomes the
Go-to-page button once a page map exists, so it must meet the hit-region rule.
#129 already narrowed the AX5/dark audits to exempt only `readerTitleLabel`; do the
same here. If the narrowed audit fails, fix the control (min 44pt hit target), not the test.

## 2. Real-HTML teammate-quote render test (from #131 / 0123)
The teammate-quote locator is unit-tested only on the plain-string path. Add a
reader-render test that opens an EPUB chapter whose quoted passage spans inline
elements (`<em>`, `<a>`, `<span>`, a soft hyphen or line break), places a teammate
quote there, and asserts it highlights/lands on the right text. Use existing
ReaderRender fixtures/helpers; add a minimal fixture if needed.

## Acceptance
- Both tests pass on the mini via `guirun buildq` (Fast plan + ReaderRender plan green).
- Run each new/changed test 3x sequentially; no flakes. No synthetic CPU load.
- Report in `.task-report.md`.
