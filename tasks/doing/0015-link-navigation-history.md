---
id: 0015
title: Back/forward history for in-book link jumps
owner: codex (coordinator t1b)
depends-on: none
spec: dev-docs/designs/vreader-fidelity-v1/project/design-notes/reader-navigation.md (existing navigation; no link-history design, see UI direction)
branch: task/0015-link-navigation-history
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

## UI direction

The design bundle in `dev-docs/designs/vreader-fidelity-v1` has no
back/forward link-history control ("Tap to go back" in
`reader-navigation.md` is a page-turn hint). The archived upstream
design-only rule does not apply here (see AGENTS.md), so build a minimal
affordance that matches the existing reader chrome: after a link jump, show a
small "Back" pill (and "Forward" once you've gone back) that uses the chrome's
existing styles and theme colours, and hides with the chrome. Describe it with
a simulator screenshot path in the report. The owner may restyle it later.

Integration point: hook only the Readium navigator's link-activation path
(`ReadiumEPUBHost` and related files). Leave the legacy WKWebView/Foliate
coordinators alone, since task 0012 removes them. Clear the history when the
book closes. If a target locator's resource is gone, drop that entry and skip
it.

## Done when

Unit tests on the history model (push, back, forward, forward cleared on new
link, bound, restore exact locator). Simulator test: follow three footnote
links, go back three times to the start, forward again. Report says which
affordance was built and includes a screenshot path.
