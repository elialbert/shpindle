---
id: 0072
title: Settings slider and scrubber follow-ups (tap lag, VoiceOver, pan direction, drag stutter)
owner: Claude Sonnet (coordinator t1b) (coordinator t1b)
depends-on: 0064, 0071
branch: task/0072-slider-followups
---

# 0072 Settings slider and scrubber follow-ups

## Why
Smooth-reading follow-ups left by PR #71 (0064) review (logs on coordinator side) and earlier slider notes:
1. A tap on a settings slider track lags ~0.3 s because the single tap waits for the double-tap (reset-to-default) recognizer to fail.
2. The slider's VoiceOver representation changes structure when the value leaves its default (element appears/disappears) — it should stay one adjustable element with a stable label; reset exposed as a custom action.
3. Horizontal-vs-vertical pan is decided from velocity, not translation, so slow diagonal drags can steal the sheet's vertical scroll (or vice versa).
4. Dragging the reader progress scrubber re-renders the reader body on every tick (possible stutter); and a superseded jump's late completion callback can end a newer hold.

## Scope
1. Track tap applies immediately (no double-tap wait); keep double-tap-to-reset working (e.g. apply on first tap and let a double tap reset, or move reset to a long-press/custom action — pick the least surprising, say why).
2. Stable accessibility element: `.accessibilityAdjustableAction`, value text, reset as `accessibilityAction(named:)`.
3. Decide pan direction from accumulated translation past a small slop (~8–10 pt), not velocity.
4. Scrubber: only the scrubber/labels update during drag; the reader body updates on release (or throttled). Guard jump completions with a generation token so a stale callback can't end a newer hold.
5. Unit/UI tests for 1, 3 and 4 where practical; keep the 0071 audits green.

## Gates
- Fast plan green; three accessibility audits still green.
- Report: before/after for each item, and anything left for Eli's phone check (haptic feel).
