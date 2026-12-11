---
id: 0143
title: Position-offer + device-library edge cases (#110, #116 deferred)
owner: claude-sonnet (coordinator t1b)
depends-on:
branch: task/0143-offer-devicelib-edges
---

# 0143 — Position-offer and device-library edge cases

Small correctness leftovers from the #110 (0101) and #116 (0107) reviews. Sonnet task.

## Position offers (#110)
1. Go marks the offer answered even when the local position write fails. Only mark it answered after the write succeeds.
2. An open offer is not cleared when the server position is deleted. Clear it.
3. The offer is not checked against `file_sha256`. Ignore or clear offers for a different file.
4. The offered PDF page is not bounds-checked. Clamp it, or drop the offer.
5. An epoch reset drops answered offers, so those revs can be offered again. Keep the answered rev high-water mark across an epoch reset, or justify why not.

## Device library (#116)
6. **P2-5:** compute `fileSha256` from the on-disk file after import, not from the server list record.
7. **deviceGone (410):** the pass currently ends without backoff, so it retries on every foreground. Add backoff, or stop until re-registration.

## Acceptance
- Each item has a unit test, or the report explains why it is not applicable.
- The Fast plan is green via `guirun buildq`.
- No busy loops, stress tools or synthetic CPU load on the shared mini.
