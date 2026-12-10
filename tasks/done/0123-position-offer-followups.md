---
id: 0123
title: Position offers + quotes P3s (#114 deferred) + reopen-page test flake
owner: claude-sonnet (coordinator t1b)
depends-on:
branch: task/0123-position-offer-followups
---

# 0123 — Position-offer and quote follow-ups

Leftovers from the #114 (0105) review, plus one flaky test.

## Wanted
1. **Offer re-show:** after a failed store or a replaced offer, the refresh re-shows the same banner. Suppress an offer whose locator the user just navigated to.
2. **Read-path save:** `openPositionOffer` saves from a read path when it drops an offer. Move that save out of the read path.
3. **PDFKit on refresh:** PDFKit work runs on every refresh while a PDF offer is open. Cache it or skip it when nothing changed.
4. **Short own quotes:** an own quote of 3 characters or fewer makes every occurrence inside a teammate quote passive. Require a minimum length, or anchor by position.
5. **Go on a non-local book:** Go on a non-local or unlinked book returns false and never closes the offer. Close it, or hide Go.
6. **Part anchoring test:** add a test for teammate quotes that span inline elements.
7. **Flaky test:** `ReadiumEPUBReopenPageTests.testRestoreSlowerThanTheFallbackShowsOnlyTheSavedPage` times out under load (seen on 0114). Find the cause: the test's timing assumption or a real race. Fix it, without just raising a timeout unless the report justifies that.

## Constraints
- Don't touch `scripts/run-tests.sh` or `ci.yml`.

## Gates
- Fast plan and `--plan ReaderRender` pass.
- There is a test per item. Item 7 runs 5× in a row under a parallel load and stays green.

## Report
The usual `.task-report.md`, including the phone-check steps.
