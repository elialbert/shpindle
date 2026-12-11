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

## Resolution

Verified on origin/main (52d0662a). All seven items were already fixed or justified by earlier tasks; no code changed in 0143. Line numbers are on main at that commit.

1. **Go answers only after the write succeeds: fixed.** `answerPositionOffer` (`PersistenceActor+ShpindexPositionOffer.swift:95`) sets `written` from `writeLocalPosition` (`:118-129`), returns false on `guard written` (`:130`) and rethrows on error, both before `offer.answeredRev = rev` (`:142`). Tests: `ShpindexPositionOfferTests.swift:263` (Go success path), `:400` and `:419` (no local book, so nothing to write). There is no dedicated test that forces `writeLocalPosition` to fail; that branch is covered by code reading only.
2. **Server position deleted clears the open offer: fixed.** `closePositionOffer` (`PersistenceActor+ShpindexPositionOffer.swift:237`) is called from `PersistenceActor+ShpindexPosition.swift:122` (deleted row), `:141`, `:191` (gone push answer) and `PersistenceActor+Ink.swift:493` (purged book). Tests: `ShpindexPositionOfferTests.swift:499` (deleted server position), `:513` (gone push answer).
3. **Offer checked against `file_sha256`: fixed.** `recordPositionOffer` (`PersistenceActor+ShpindexPositionOffer.swift:187`) drops a row whose `file_sha256` differs from the local file's (`:202`). Test: `ShpindexPositionOfferTests.swift:523`.
4. **PDF page bounds: fixed by dropping the offer.** `offerFits` (`PersistenceActor+ShpindexPositionOffer.swift:257`) is checked on record (`:206`) and on read (`:66`); a read of an unfitting open offer returns `.unfitting` and the caller closes it (`closeUnfittingPositionOffer`). Tests: `ShpindexPositionOfferTests.swift:539` (pages 2, 3, 12), `:441` (read does not write; closing is a separate step), `:484` (page count cached).
5. **Epoch reset and the answered high-water mark: justified, not kept.** `rebasePositionStatesForEpochChange` (`PersistenceActor+ShpindexPosition.swift:219`) deletes every offer row on purpose. Server revisions restart across epochs, so keeping the old `answeredRev` would suppress valid new-epoch offers whose rev is lower, and a kept open offer could share its rev with an unrelated new one. A stale answer already on screen is rejected by the `shown:` locator check in `answerPositionOffer` and changes nothing. Tests: `ShpindexPositionOfferTests.swift:579` (old answered rev does not suppress a lower new-epoch offer), `:594` (answer to the old offer does not answer a new one with the same rev).
6. **P2-5, `fileSha256` from the on-disk file: fixed by task 0122.** `ShpindexLibraryClient.linkImported` (`ShpindexLibraryClient.swift:231`) hashes the imported file and passes it to `linkShpindexLibraryBook` as `fileSHA256` (`:236`, stored at `PersistenceActor+ShpindexLibrary.swift:26,33`). The device-library pass uses it at `ShpindexDeviceLibraryPass.swift:338` and reports it at `:347`. A file that does not hash to the server record's value is not linked (`checksumMismatch`). Tests: `ShpindexDeviceLibraryTests.swift:844` (`linkAndReportCarryTheHashOfTheFileOnDisk`), `:227` (checksum mismatch installs nothing). The other `link` paths (a copy already on the device, and upload) use the local file's own fingerprint hash, not the server record.
7. **deviceGone (410) backoff: fixed.** `ShpindexDeviceLibraryState.recordGone` (`ShpindexDeviceLibraryState.swift:132`) sets a doubling backoff (1h up to 24h) and `:128-129` holds passes until `retryAt`; the pass records it at `ShpindexDeviceLibraryPass.swift:135-139`. Tests: `ShpindexDeviceLibraryTests.swift:899` (`deviceGoneBacksOffUntilTheDelayPassesAndGrows`), `:811` (gone on the desired read is not an epoch change).

Acceptance: the Fast plan was not re-run for 0143 because no code changed.
