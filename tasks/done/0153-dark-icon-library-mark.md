---
id: 0153
title: Dark-gradient app icon, spool mark beside the gear in the library, version restarts at 1.0.0
owner: claude (worker vreader-0153)
depends-on:
branch: task/0153-dark-icon-library-mark
---

## Goal
Eli (2026-12-11): "do the icon background on device in a super dark gradient, the
app icon for launching. and then also put the icon upper left next to gears in main
library view."

## Scope
1. **App icon.** Re-composite `docs/brand/spool.png` (transparent 1024 px) over a
   very dark gradient in place of today's cream (#f3ece0). Near-black throughout, for
   example #17191f at the top to #050506 at the bottom: a visible but subtle gradient.
   Keep the spool's size, position and colours as they are in the current icon.
   Output an opaque 1024 px RGB PNG with no alpha to both
   `docs/brand/spool-appicon-1024.png` and the AppIcon set. Commit the small script
   that makes it (no new packages). The default icon is the dark one, so it looks the
   same in light and dark home-screen modes.
2. **Library mark.** Add the spool to the asset catalogue as a transparent image
   (sensible 1x/2x/3x sizes, not the 1024 px original) and show it in
   `LibraryNavBar`, leading side, immediately beside the Settings gear. Match the
   pill height and spacing. It is decoration: no tap action, hidden from VoiceOver.
   No background tile unless the mark is unreadable on the library's light or dark
   shell. Update the layout comment in that file.
3. **Version restarts at 1.0.0.** Eli: "what is version 3.72.0? lets start
   incrementing, or maybe start from 1.0". 3.72.0 is upstream VReader's number. Set
   `MARKETING_VERSION: 1.0.0` in `project.yml` and run xcodegen. Leave
   `CURRENT_PROJECT_VERSION`. Keep the value on its own unquoted line: the factory's
   deploy script reads it, replaces the patch with the merges since that line last
   changed, and sets the build number to the commit count. Add a short note on this
   beside the setting. Settings already shows version and build; check it still does.

## Constraints
- The nav bar must still fit on the narrowest supported iPhone and at the largest
  accessibility text size, with Settings, Search, Shpindex and More all tappable.
- Task 0152 will dim library chrome at low brightness; keep the mark a plain view so
  it can take that modifier.
- Do not rename the app or touch other branding (that is 0117).

## Gates
- Test that the icon PNG in the built asset is 1024 px and opaque, and that its corners are dark.
- Existing library nav bar tests pass; Settings still opens from the gear.
- Fast plan green via guirun buildq.
- Screenshots saved outside the repo: home screen icon, library in light, library in
  dark, library on the narrowest supported iPhone.

## Phone check
The home-screen icon has a near-black gradient behind the spool. The library shows
the spool at the upper left beside the gear.
Settings shows version 1.0.x, and the number goes up with each deploy.
