---
id: 0017
title: Rebrand to Shpindle (README, display name, app icon)
owner:
depends-on: booksync 0017 (spindle mark in elialbert/shpindex docs/brand/), vreader 0007 and 0009 merged
spec: none
branch:
---

# 0017 — Rebrand vreader → Shpindle

Owner request (Eli, 2026-12-06): rename the iOS app **vreader → shpindle**
and the server **booksync → shpindex**, with new names, logos and icons; "the
icon can be a spindle looking thing". Put in the README that this is Eli's
fork, that it is public but mainly designed for personal use for now, and that
it is meant to be paired with the server, and why.

## Wanted

1. **App icon.** Copy `docs/brand/shpindle.svg` and `shpindle-1024.png` from
   booksync (raw.githubusercontent.com/elialbert/shpindex/main/docs/brand/)
   into `docs/brand/`. Replace the AppIcon asset-catalogue images with
   renders from it, covering every size and appearance the current AppIcon
   set declares; a single 1024 universal image is fine if the set uses that.
   Replace `docs/icon.png`.
2. **Display name:** `CFBundleDisplayName` becomes **Shpindle** (in
   `project.yml`, then `xcodegen generate`). Update any user-visible "VReader"
   strings in the UI (about screen, settings, launch screen, alerts) to
   "Shpindle", unless they refer to upstream VReader.
3. **README:** replace the fork blurb and the upstream header with a Shpindle
   section:
   - **What it is:** Shpindle is Eli Albert's fork of
     [lllyys/vreader](https://github.com/lllyys/vreader): a calm EPUB reader
     for iPhone, paged Readium mode only, with no AI and no telemetry.
   - **Status:** public, but designed mainly for Eli's personal use right
     now. Not on the App Store, and features may change or disappear.
   - **Paired with Shpindex** (github.com/elialbert/shpindex, a self-hosted
     sync server). Why: the plan is for books, reading positions, highlights
     and notes to live on a server you control, with no vendor account, so
     position follows you between devices and a household can share a
     library. Say plainly that the app's sync client is **not built yet**
     (planned).
   - Credit and licence: keep upstream attribution and the existing LICENSE
     and THIRD_PARTY_NOTICES untouched.

   The upstream README content may move below a clear "Upstream VReader
   README" heading or be trimmed, but keep the credit.

## Keep (owner-may-flip, record in .task-report.md)

Do **not** rename the bundle identifier (`com.vreader.app`; changing it
installs as a separate app and loses local data), the Xcode target, scheme or
Swift module `vreader`, or the folder names. This is display branding only.
(The GitHub repo itself was renamed to elialbert/shpindle on 2026-12-06;
update README/doc links that point at github.com/elialbert/vreader, but
leave links to upstream lllyys/vreader alone.)

## Done when

- Build and unit tests are green; `xcodegen generate` produces no stray diff.
- Simulator screenshots of the home-screen icon and the library screen go in
  `~/factory-wt/shots-0017/` for the coordinator to check.
