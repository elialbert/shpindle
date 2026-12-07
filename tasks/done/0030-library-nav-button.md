---
id: 0030
title: Library view — Shpindex library button moves into the nav bar
owner: agy
depends-on: 0029
branch: task/0030-library-nav-button
---

# 0030 — Shpindex library button into the nav bar

Owner request 2026-12-06: "move the library shpindle button up into the nav while
replacing one or more of those older nav buttons, on the ios library view. it
doesnt need its own weird blue button in middle of page".

## Scope
- Remove the prominent blue in-content Shpindex library button from the iOS
  library view.
- Add a Shpindex library toolbar item in the library view's navigation bar
  (SF Symbol, accessibility label "Shpindex library"), opening the same screen.
- Free nav space by removing toolbar items for features the owner has approved
  cutting (CloudKit sync, web-novel/book sources, WebDAV backup, OPDS, stats,
  replacement rules — whichever have library-view nav buttons). Remove only the
  **buttons** here; the features themselves are deleted by later tasks, so keep
  them reachable from Settings if they already are, and don't delete their code.
- Keep the nav bar to at most ~3 trailing items; group rarely used ones in a
  "…" menu if needed.
- Signed-out state: the button still shows and leads to the existing sign-in flow.

## Acceptance
- UI/unit tests updated for the moved entry point (no test references the old button).
- Simulator screenshots of the library view (signed out and signed in if
  practical) saved under /Users/elialbert/factory-wt/shots-0030/ (not in the repo).
- Full default test plan passes.
