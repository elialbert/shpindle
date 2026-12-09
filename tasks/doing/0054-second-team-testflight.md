---
id: 0054
title: Build for a second signing team (Sara) + TestFlight upload
owner: claude (coordinator t1b)
depends-on: —
branch: task/0054-second-team-testflight
---

# 0054: second signing team and TestFlight

Eli wants to give the app to Sara. She has a paid individual developer
account, and Eli is an Admin on her team. Eli's phone keeps its current
personal-team build. Sara gets a separate app with its own bundle ID, signed
by her team and shipped through TestFlight.

## Scope
1. **Signing variants without forking the project.** Add a committed
   xcconfig (or build settings driven by a variable) that selects
   `DEVELOPMENT_TEAM` and the bundle ID per variant:
   - default: the current team, `com.vreader.app` (unchanged, so Eli's
     installs keep their data);
   - `sara`: her team ID with a distinct bundle ID (proposed
     `<her-prefix>.shpindle`; the coordinator fills in the real values).
   Team IDs are not secrets, but put them in a git-ignored local xcconfig if
   that keeps the repo clean. App group or keychain identifiers that embed the
   bundle ID must follow the variant.
2. **Display name.** Same name ("Shpindle") for both. Optional `DEBUG`-only
   suffix.
3. **Server URL.** The app must let a fresh install point at Eli's shpindex
   server through the existing setup flow (no hard-coded host). Verify this.
   Change nothing if it already works.
4. **Release archive + upload script** (`scripts/testflight.sh <variant>`):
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
- Renaming the default bundle ID (separate, later; it would lose Eli's data).
- App Store release.

## Done when
- The default-variant build is unchanged, and the Fast plan is green.
- `scripts/testflight.sh sara` produces a signed .ipa locally. The coordinator
  runs the actual upload after the App Store Connect app record exists.
- The worker never installs to any phone and never uploads.
