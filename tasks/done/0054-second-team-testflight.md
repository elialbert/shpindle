---
id: 0054
title: Build for a second signing team (Sara) + TestFlight upload
owner: claude (coordinator t1b)
depends-on: —
branch: task/0054-second-team-testflight
---

# 0054: second signing team and TestFlight

Eli wants to give the app to Sara. She has a paid individual developer
account, and Eli is an Admin on her team. The app ships through TestFlight.

**Decision (Eli, 2026-12-08):** task 0038 is folded in. There is one signing
setup, not two variants, and the default bundle ID is renamed. Local data on
Eli's phone is lost (new app ID); that is accepted. No migration code.

## Scope
1. **Signing.** In `project.yml`: `DEVELOPMENT_TEAM = W4Y247UA65`; bundle IDs
   `com.elialbert.shpindle`, `.tests`, `.uitests` (were `com.vreader.*`).
   Identifiers that embed the old bundle ID follow. `xcodebuild
   DEVELOPMENT_TEAM=... PRODUCT_BUNDLE_IDENTIFIER=...` overrides keep working.
2. **Display name.** "Shpindle". Optional `DEBUG`-only
   suffix.
3. **Server URL.** The app must let a fresh install point at Eli's shpindex
   server through the existing setup flow (no hard-coded host). Verify this.
   Change nothing if it already works.
4. **Release archive + upload script** (`scripts/testflight.sh`, no variant argument; uploads only with `--upload`):
   - `xcodebuild archive` + `-exportArchive` with an `ExportOptions.plist`
     (method `app-store-connect`, automatic signing,
     `-allowProvisioningUpdates`);
   - upload with `xcrun altool`/`notarytool`-era equivalent (prefer an App
     Store Connect API key passed by env path, never committed;
     fall back to Xcode's logged-in account);
   - auto-increment `CURRENT_PROJECT_VERSION` from the timestamp or git count;
   - set `ITSAppUsesNonExemptEncryption = NO` in Info.plist, so TestFlight
     doesn't ask each time (the app uses only standard HTTPS).
5. **Docs.** A short `docs/testflight.md`: one-time setup (App Store
   Connect app record, internal tester group, API key location) and the
   per-release command.

## Out of scope
- App Store release.

## Done when
- The Fast plan is green; simulator tests need no signing setup.
- `scripts/testflight.sh` produces a signed .ipa locally. The coordinator
  runs the actual upload after the App Store Connect app record exists.
- The worker never installs to any phone and never uploads.
