---
id: 0015
title: Back/forward history for in-book link jumps
owner: unassigned
depends-on: needs-design issue (see Design gate)
branch:
---

# 0015 — Back/forward history for in-book link jumps

## Problem (owner, 2026-12-06)

Tapping an in-book link (footnote, endnote, TOC-style cross-reference,
"see chapter 3") jumps elsewhere in the book, and it is easy to lose your
place. There is no way to get back.

## Wanted

Browser-style history for internal links:

- Before following an in-book link (Readium link navigation), push the
  current locator onto a **back stack** and clear the **forward stack**.
- A visible "go back" affordance while the back stack is non-empty. Tapping
  it pops the back stack, pushes the locator it left onto the forward stack,
  and navigates there. Several links in a row give back, back, back.
- A matching "go forward" affordance while the forward stack is non-empty.
- Page turns, scrubber moves and TOC jumps are not link follows. Decide in
  the design whether a TOC or scrubber jump also pushes history (conservative
  default: yes for TOC and scrubber jumps beyond the current chapter, no for
  page turns).
- Stacks are per reading session of a book, in memory (conservative default;
  persisting across launches is owner-may-flip). Bounded (e.g. 50 entries).
- Restore the exact locator (including progression within the resource), not
  just the chapter. External (http) links are unaffected.

## Design gate (rule 51, `.claude/rules/51-no-self-designed-ui.md`)

The go-back/forward affordance is new UI. Checked `dev-docs/designs/`:
`vreader-fidelity-v1/project/design-notes/reader-navigation.md` covers
chapter navigation, tap zones and the page indicator, but depicts **no
back/forward link-history control** (its "Tap to go back" caption is a
page-turn hint, not link history). So this task must NOT start
implementation until a `Design needed: link back/forward affordance for
reader` GH issue (labels `enhancement`, `needs-design`) exists and its
design bundle is committed under `dev-docs/designs/`. The coordinator files
the issue; the worker implements the history model only if the
design is delayed (pure logic, unit tests, no visible UI).

## Done when

Unit tests on the history model (push, back, forward, forward cleared on new
link, bound, restore exact locator). Simulator test: follow three footnote
links, go back three times to the start, forward again. Report says which
affordance from the design bundle was implemented.
