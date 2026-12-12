---
id: 0175
title: Vendor Readium as in-repo source (fully embedded, easy to hack)
owner: claude
depends-on: none
branch: task/0175-vendor-readium
---

# 0175 Vendor Readium as in-repo source (fully embedded, easy to hack)

Decision (Eli, 2026-12-12, after the 0173 spike): "pull it in in such a way that its fully embedded and simple to hack on going forward." We own Readium from now on, with no intent to track upstream.

## Why
The 0173 spike showed the biggest reopen and speed wins are changes inside Readium (anchor restore in `EPUBReflowableSpreadView`, removing the fixed 0.2 s/0.3 s spread-load sleeps), and owning it lets us delete ~1,550 lines of bridge glue. This task only moves the code in. No behaviour change.

## Do
1. Copy readium/swift-toolkit at exactly the pinned version (3.9.0, see `project.yml` `packages.Readium`) into the repo, e.g. `Readium/` at the repo root, as plain committed source (no submodule, no subtree remote, no fetch at build time).
2. Wire it so the app builds from that source and imports stay unchanged (`ReadiumShared`, `ReadiumStreamer`, `ReadiumNavigator`). Pick the simplest setup that is easy to edit in Xcode and rebuilds incrementally: a local path package in `project.yml` is the default; compiling the sources straight into app targets is fine if it is simpler. Remove the remote Readium package and its Package.resolved entry.
3. Keep only what we link: Shared, Streamer, Navigator and their internal pieces. Drop LCP, OPDS, adapters, upstream CI, upstream docs-site/test apps. Readium's own third-party deps (e.g. ZIPFoundation, Fuzi, SwiftSoup, whatever 3.9.0 uses) may stay as pinned SPM packages; say which in the README.
4. Navigator JS: include the TypeScript/JS sources that produce the bundled scripts under the Navigator assets, plus a one-command rebuild script (`scripts/readium-js-build.sh` or similar) and a note on the toolchain it needs. The committed built bundles stay so a normal app build needs no node.
5. Readium's unit tests: keep the ones for the modules we keep if they run cheaply under our plans; otherwise drop them and say so. Do not add them to Fast if they slow it noticeably.
6. `Readium/SHPINDLE.md`: origin (upstream URL, tag, commit sha), BSD-3 licence kept (`LICENSE` plus source headers untouched), "we own this fork, no upstream tracking, edit freely", layout map of the main files (spread views, `EPUBNavigatorViewController`, JS assets), how to rebuild JS, and the list of what was dropped.
7. AGENTS.md: short section pointing at `Readium/SHPINDLE.md`; Readium code follows the same rules as app code (tests, review). Exclude `Readium/` from any lint/format steps that would rewrite it wholesale, but don't otherwise special-case it.
8. Verify the 0173 spike patch still applies: `git apply --check` of `docs/spikes/0173-readium-anchor.patch` (on branch `task/0173-content-anchor-positions`) against the vendored tree, path-adjusted. Report the result; do not apply it.

## Acceptance
- [ ] Clean build from a fresh clone with no network access to github.com/readium (no remote Readium package left).
- [ ] App source imports unchanged; zero behaviour change (no Readium edits besides build wiring).
- [ ] Fast, ReaderRender and ReaderIntegration green (`scripts/deploy-gate.sh` passes).
- [ ] Clean-build and incremental-build times before/after in the report (editing one Navigator .swift file, then building).
- [ ] JS rebuild script works and reproduces the committed bundles (or the report says exactly how they differ).
- [ ] `Readium/SHPINDLE.md` and the AGENTS.md pointer exist; LICENSE kept.
- [ ] Spike patch `git apply --check` result reported.
