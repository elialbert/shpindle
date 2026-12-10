---
id: 0075
title: Line spacing slider gets tick stops like font size
owner: Claude Sonnet (coordinator t1b) (coordinator t1b)
depends-on: 0072
branch: task/0075-line-spacing-stops
---

# 0075 Line spacing slider with tick stops

## Why
Eli (2026-12-09, phone): "make line height have the nodes on slider like font size." Font size uses a stepped `SettingsSliderRow` with visible tick marks at `TypographySettings.fontSizeStops`; line spacing uses a continuous `range:`.

## Scope
1. Add `TypographySettings.lineSpacingStops` (sensible evenly spaced values covering the current `lineSpacingRange`, including the current default as a stop) and use the same `stops:` form of `SettingsSliderRow` in `ReaderSettingsPanel.lineSpacingSection`, matching font size behaviour (snapping, ticks, haptics, a11y adjustable increments, the 0072 slop/scrubber behaviour, reset-to-default action).
2. Existing stored line-spacing values that are not on a stop: snap to the nearest stop on display/first change; never crash or lose the value silently on load.
3. Keep per-book sync working.

## Gates
- Unit tests for the stops (default is a stop, ordered, within range, nearest-stop snapping of legacy values).
- Fast plan green; ReaderSettings UI/a11y tests green.
