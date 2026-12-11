---
id: 0146
title: Open-snapshot freshness (stale picture after highlight/ink/selection)
owner: claude-sonnet (worker vreader-0146)
depends-on:
branch: task/0146-open-snapshot-freshness
---

## Goal
The last-page picture shown over the reader while the live page loads (task 0077) must match what the page will actually look like. Today it can show a page without a new highlight or ink stroke, with a selection caret baked in, or with the wrong text-brightness tint, then visibly change at reveal. Smooth reopen means the picture and the live page agree.

## Scope
1. **Re-save after in-place page change.** `OpenSnapshotModel.captureNow(key:)` (vreader/Views/Reader/OpenSnapshotModel.swift:78) returns early when `key == lastSavedKey`, and `OpenSnapshotKey` (OpenSnapshotStore.swift:20) holds only book/href/progression/theme/font/size/spacing/cjk/size/scale/sizeClass/customBackground. A highlight, note or ink stroke added on the same page does not change the key, so the stored picture stays stale for the whole session (NOTES #84 P3; verified on origin/main). Fix: invalidate `lastSavedKey` (or add a cheap content revision to the save decision, not necessarily to the on-disk key) when decorations/ink for the visible page change, so the leave-time capture runs again.
2. **Text brightness in the key.** `OpenSnapshotKey` has no text-brightness offset (the EPUB dark-theme Display setting). Add it (rounded) so a tint change misses the cache instead of showing the old tint. Check `ReadiumEPUBHost+Snapshot.swift:14` where the key is built; confirm the setting name there before adding.
3. **No selection or caret in the picture.** `ReadiumEPUBHost+Snapshot.swift:39` calls `captureNow` with whatever is on screen. If a text selection is active when the reader leaves, skip the capture (keep the previous picture) or clear the selection first. Choose skip: it never touches the user's state.
4. **Rotation mid-open.** `OpenSnapshotOverlay` (OpenSnapshotModel.swift) stretches the shown picture to `proxy.size` after a rotation until reveal (NOTES #84 P3). When the overlay size no longer equals the key's `width`x`height`, dismiss the picture immediately (`dismiss()`), as a wrong-size picture is worse than the plain page.

## Out of scope
- Changing the on-disk store format, size cap or LRU.
- The Readium 100 ms / 0.2 s / 0.3 s sleeps (READIUM-PATCHES.md).
- Ink cross-device drift.
- Any change to how the live page restores (0058 fast path).

## Acceptance
- Unit tests (vreaderTests/Views/Reader, next to the existing OpenSnapshot tests): same-key capture is skipped when nothing changed and runs again after the "content changed" signal; key differs when text brightness differs; capture is skipped with an active selection; a size change after the picture is shown dismisses it.
- No change to the benchmark open path: the cold/reopen trace marks (`snapshotShown`, `snapshotCleared`) still fire as before; state in the report whether `ReaderRenderFrameTests` reopen cases are unchanged.
- Fast plan green via `guirun buildq`. Do not run synthetic CPU stress or busy loops on the shared mini.

## Model: claude-sonnet
