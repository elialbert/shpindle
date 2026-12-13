---
id: "0210"
title: Position sync keeps the anchor upgrade when only the anchor differs
owner: claude (coordinator t1b)
depends-on: ""
branch: task/0210-anchor-aware-sameplace
difficulty: Sonnet (small, test-driven; data/position safety)
---
# 0210: `samePlace` ignores content anchors, so an anchor upgrade can be dropped

## Why
PR #184 (0173) review follow-up (a): `ShpindexPositionLocator.samePlace` (`Shpindle/Services/Ink/Sync/ShpindexPositionSync.swift`) compares only href, progression and position. A local locator that carries a content anchor (0173) is treated as equal to a server position with the same pagination but no anchor, so the upload is skipped and the server keeps the weaker, layout-dependent position. Other devices (different font size / screen) then restore by progression instead of by text anchor. Callers: `PersistenceActor+ShpindexPosition.swift` (~47, ~51 skip-if-same), `PersistenceActor+ShpindexPositionOffer.swift` (~101, ~214), `ReaderContainerView+PositionOffer.swift` (~110).

## Do
1. Make the mixed legacy/anchored case explicit. Local anchored vs server unanchored (same place otherwise) is NOT the same for the upload decision (push the upgrade once). Server anchored vs local unanchored must not trigger a push that strips the anchor. Two anchored locators with the same anchor are the same; differing anchors with the same pagination are not.
2. Keep the "offer a position from another device" path (`...PositionOffer`) from showing a prompt when the only difference is anchor presence (same visible place): add a separate predicate or parameter rather than one meaning for both uses.
3. Tests first (`ShpindexPositionSyncTests`, plus the persistence-actor tests that cover skip-if-same): the four anchor combinations, and that a pushed upgrade does not loop (second call after the server echoes it is a no-op).

## Done when
- [ ] Anchor upgrade is pushed exactly once, never downgraded, no offer prompt for an anchor-only difference.
- [ ] New unit tests cover the combinations above; Fast plan green.
- [ ] No change to the wire format or the booksync spec.
