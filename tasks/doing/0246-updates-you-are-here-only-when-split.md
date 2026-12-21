---
id: 0246
title: Updates: show "You are here" only where it splits a row
owner: claude (coordinator t1b)
depends-on: []
branch: task/0246-updates-you-are-here-only-when-split
---

# 0246 — Updates: show "You are here" only where it actually splits a row

## Why
Eli (2026-12-21): "a tweak to updates- it now seems to have the 'you are here' line underneath every group". Since 0245 each Updates row is one teammate sitting, so most rows are entirely behind the reader. `UpdateCenterTeamNotes` draws the "You are here" marker whenever the reader has a position, so it sits under the notes of nearly every expanded row, where it says nothing.

## What
In `Shpindle/Views/UpdateCenterTeamNotes.swift` (expanded Updates row only; leave the in-reader HighlightsSheet marker alone):
- All notes behind the reader (ahead is empty): no marker. Just the notes, then "Open book".
- Notes both behind and ahead: marker between them, then the "N ahead of you — Show" toggle (as today).
- All notes ahead (read is empty): no marker; show only the "N ahead of you — Show" toggle (it already says they're ahead).
- No reading position: unchanged (all notes, no marker).
Keep the accessibility identifiers. Update `UpdateCenterUITests` (line ~53 asserts the marker exists) so its fixture still has notes on both sides of the reader where it asserts the marker, and add a check that a row whose notes are all behind shows no marker.

## Gates
- UpdateCenterUITests and UpdateCenterDeepLinkUITests pass; Fast plan passes.
- Small diff (UI tweak); no change to grouping, deep links or the reader.
