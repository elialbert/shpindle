# 0037: complete third-party licence notices

Status: doing (claude)

## Goal
`THIRD_PARTY_NOTICES.md` and `ThirdPartyNoticesView.swift` list every third-party component that actually ships in the app, with its licence and required notice text, and nothing that no longer ships.

## Scope
1. Inventory what actually ships on current main: Swift packages (Package.resolved, including Readium's transitive packages, e.g. CryptoSwift, SwiftSoup, Fuzi, ZIPFoundation, Zip, DifferenceKit), vendored C code (e.g. libmobi, miniz, if still present after the Kindle move to Shpindex in 0033), bundled JS (e.g. zip.js, fflate, foliate-js, if still present after 0012), and bundled fonts (Literata, Source Serif 4; Inter is being removed in PR #41).
2. For each shipped component: name, version, licence, copyright line, and the full licence text where the licence requires it (MIT/BSD/zlib/Apache-2.0 notice). Take the text from the component's own LICENSE file in the repo or the resolved package checkout; do not paraphrase.
3. Update both `THIRD_PARTY_NOTICES.md` and `ThirdPartyNoticesView.swift` (content only; do not restructure Settings). Prefer one source of truth if cheap (e.g. the view reads the bundled markdown), otherwise keep them in sync and add a test that checks both list the same components.
4. If anything LGPL (e.g. libmobi) still ships, flag it at the top of the report; do not remove it.

## Out of scope
Settings layout (0041), removing any component, build settings, DebugBridge.

## Done when
Every shipped third-party component is listed with correct licence text; nothing unshipped is listed; build + Fast plan green; report lists the inventory with where each item was found.
