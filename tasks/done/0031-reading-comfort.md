---
id: 0031
title: Reading comfort — dimmer text at night, Kindle-like typography
owner: codex
depends-on: 0026
branch: task/0031-reading-comfort
---

# 0031 — Reading comfort

Owner request 2026-12-06 (paraphrased): the reading text is too bright. In bed at
night with screen brightness all the way down, the text should be very dark. At
normal brightness the text should already be dimmer than an ordinary white UI
element. Separately, the text looks "busier" / "closer together" than on a Kindle.

## Scope
1. **Text brightness (dark/night themes).** Default dark-theme body text colour
   well below UI white (start ~#B4B4B4; owner-may-flip, make it a single constant).
   **Auto-dim** tied to `UIScreen.main.brightness`: as brightness falls, the
   text colour falls toward ~#505050 at minimum brightness (smooth curve,
   updated on `UIScreen.brightnessDidChangeNotification`, cheap — no reflow,
   just a CSS colour/preference update). A **manual text-brightness slider** in
   reading settings overrides/offsets the auto value; persist it. Light theme:
   body text a soft near-black, not pure #000 on pure #FFF (sepia unchanged
   unless trivially consistent). Applies to the Readium EPUB reader; PDF only
   if there is an existing cheap hook (otherwise list as follow-up).
2. **Typography pass vs Kindle.** Measure the current effective Readium
   defaults (line-height, paragraph spacing/indent, page margins, letter/word
   spacing, hyphenation, justification, font). Move the defaults toward
   Kindle-like: line-height ≈ 1.5, modest paragraph spacing or first-line
   indent (not both), comfortable side margins, hyphenation on with
   justification, no extra letter spacing, a good serif default. Keep user
   overrides working. Report a before/after table of values.

## Out of scope
New themes, font downloads, per-book settings, PDF reflow.

## Acceptance
- Unit tests for the brightness→colour curve and slider override/persistence.
- Settings migration safe for existing users (existing explicit user choices win).
- Simulator screenshots (dark at full/min brightness, light) saved under
  `/Users/elialbert/factory-wt/shots-0031/` (not in the repo) for the coordinator.
- Full default test plan passes.
