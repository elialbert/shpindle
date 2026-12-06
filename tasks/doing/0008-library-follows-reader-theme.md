---
id: 0008
title: Library and app chrome follow the reader's theme
owner: codex
depends-on: PR #2 (fork setup)
branch: task/0008-library-theme
---

# 0008 — Library and app chrome follow the reader's theme

## Problem

The owner reads in dark mode (selected in the book view's theme setting),
but the library view stays light.

## Wanted

The library and all non-reader screens follow the reader's theme: dark
reader theme → dark app (`preferredColorScheme(.dark)` or the equivalent at
the root). Sepia or other reader themes map to light or dark sensibly. Light
mode doesn't need polish beyond not breaking, but **the app must never be
light when the reader theme is dark.**

## Done when

A unit test covers the theme-to-color-scheme mapping. Simulator screenshots
of the library with a dark reader theme show it dark.
