---
id: 0011
title: Reader chrome appears at the same time as the status bar
owner: agy
depends-on: PR #2 (fork setup)
branch: task/0011-chrome-timing
---

# 0011 — Reader chrome appears at the same time as the status bar

## Problem

In full screen, tapping to show the reader chrome: the iOS status bar (time,
battery) fades in first, and only a split second later do the app's toolbars
appear. They should appear (and disappear) together.

## Wanted

The status bar and the reader toolbars animate in and out together, with
the same timing curve and no delay. Likely causes: toolbars waiting on a
layout pass after the status-bar change, a sequential animation, or a delay
in the toggle path. Drive both from the same state change and animation
transaction.

## Done when

Simulator screen recording or before/after frames show them appearing
together, in both directions. The report names the cause.
