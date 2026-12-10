# DebugBridge — feature #44

DEBUG-only `vreader-debug://` URL scheme that drives the app from outside (e.g. an AI agent or CI test) for autonomous reproduction, verification, and debugging. Compiled out of Release builds.

## When to use it

- Reproducing bugs without a 30-step manual UI sequence.
- Driving the verification harness in feature #45.
- Asserting on app state in JSON instead of pixels.

If you're writing user-facing code, this isn't your file.

**Companion — real gestures.** DebugBridge drives *app state*; for *gestures*
(taps / swipes / app launch) the bridge has no command for, use the idb-based
`scripts/sim-tap.sh`. See [`sim-gesture-driver.md`](sim-gesture-driver.md).
Preference order: DebugBridge command → XCUITest → idb.

## Quick start

```bash
# Resolve UDID of the booted simulator. The `(Booted)` suffix is the LAST
# token; UDID is the second-to-last. Strip the parentheses around it.
SIM_ID=$(xcrun simctl list devices booted | awk '/Booted/ {print $(NF-1); exit}' | tr -d '()')

# One-time per fresh simulator: pre-grant the URL-scheme approval so iOS
# does not present an "Open in 'vreader'?" alert on the first call.
# See "iOS scheme-approval prompt" below for why this is needed.
scripts/grant-debug-scheme-approval.sh "$SIM_ID"

# Wipe library, seed a fixture, set theme.
xcrun simctl openurl "$SIM_ID" "vreader-debug://reset"
xcrun simctl openurl "$SIM_ID" "vreader-debug://seed?fixture=multi-chapter-epub"
xcrun simctl openurl "$SIM_ID" "vreader-debug://theme?mode=dark&fontSize=22"

# Compute the seeded book's fingerprint key from the imported file name.
# Importer stores files as `<format>_<sha>_<bytes>.<ext>`; the bridge's
# bookId format is `<format>:<sha>:<bytes>`.
DATA=$(xcrun simctl get_app_container "$SIM_ID" com.elialbert.shpindle data)
FILE=$(ls "$DATA/Library/Application Support/ImportedBooks/" | head -1)
KEY=$(echo "$FILE" | sed -E 's/^([a-z0-9]+)_([0-9a-f]+)_([0-9]+)\..*/\1:\2:\3/')
ENCODED=$(printf '%s' "$KEY" | sed 's/:/%3A/g')

# Open the book, settle, then snapshot. Wait before `settle`: sent ~3s after a
# first `open` it has timed out, holding every later command for 30s.
xcrun simctl openurl "$SIM_ID" "vreader-debug://open?bookId=$ENCODED"
sleep 8
xcrun simctl openurl "$SIM_ID" "vreader-debug://settle?token=ready"
xcrun simctl openurl "$SIM_ID" "vreader-debug://snapshot?dest=state.json"

# Read the state JSON from the app container.
cat "$DATA/Library/Caches/DebugBridge/state.json"
```

## URL grammar

All commands are scheme `vreader-debug://`. Host names the command. Trailing `/` is allowed; any deeper path segment is rejected. Commands run one at a time, in the order received.

| Command     | Required params                    | Optional params                     | Effect |
| ----------- | ---------------------------------- | ----------------------------------- | ------ |
| `reset`     | —                                  | —                                   | Wipe every book, the search index and persisted reader settings. Idempotent. |
| `seed`      | `fixture=<name>`                   | —                                   | Import a bundled fixture book by catalog name. |
| `open`      | `bookId=<key>`                     | `position=<str>`                    | Open a book. With `position`, seek there once the reader settles (not for EPUB). |
| `theme`     | `mode=<name>`                      | `fontSize=<int>`                    | Persist reader theme and font size. |
| `settle`    | `token=<basename>`                 | —                                   | Wait for the reader, then write `ready-<token>.json`. 30s timeout. |
| `snapshot`  | `dest=<basename>`                  | —                                   | Write app/reader state as JSON to `<dest>`. |
| `eval`      | `bridge=<basename>`, `js=<base64>` | —                                   | Run JS in the reader's web view; write `eval-<bridge>.json`. |
| `page`      | `dir=next\|prev`                   | —                                   | Turn one page (a screenful in scroll layout). Moves relative to the current EPUB position. |
| `locate`    | `highlight=<int≥0>`                | —                                   | Jump the active reader to its Nth saved highlight (0 = newest). No-op if there is no such highlight. |
| `search`    | `query=<str>`                      | `index=<int>`                       | Open the in-reader search sheet and run `query`; `index` taps that result. **Known fault:** on a simulator the sheet opens with an empty query. |
| `highlight` | `start=<int>`, `end=<int>`         | `color=yellow\|pink\|green\|blue`   | **Does nothing:** only the removed TXT/Markdown readers observed it (task 0032). The URL still parses. |
| `tts`       | `action=start\|stop`               | —                                   | Start or stop read-aloud without tapping the button. |

`page`, `locate`, `search` and `tts` do nothing when no reader is open.

### Parameter validation

- `token`, `dest`, `bridge`: `[A-Za-z0-9._-]{1,64}` and not dot-only.
- `fixture`: a name in `DebugFixtureCatalog`. For EPUB use `multi-chapter-epub`; for PDF, `multi-page-pdf`.
- `position`: PDF takes a 1-based page. EPUB is rejected with `bridge.seekUnsupportedForFormat`.
- `mode`: `dark`, `light` (alias for `paper`), `paper`, `sepia`, `oled` (alias for `dark`; the palette follows the device) or `photo`. Launch with `VREADER_FORCE_PALETTE=oled|lcd` (DEBUG) to force the Dark palette.
- `fontSize`: integer.
- `js`: standard base64 of UTF-8 source.
- `index`, `highlight`: non-negative integer.
- `start` / `end`: non-negative integers with `end > start`.
- Duplicate query keys are rejected.

## Driving the bridge from a verification flow

The bridge can be driven from two places. They are NOT interchangeable — pick the right one for the surface you control.

### HOST-driven (primary, works) — the verify cron pattern

Every verification driver under `dev-docs/verification/<feature-or-bug>/` invokes `xcrun simctl openurl` from a host-side bash script (outside any iOS sandbox). The simulator host receives the URL, the app routes it via `.onOpenURL`, and the bridge runs. This is the canonical pattern — use it for new verification flows.

```bash
# Resolve the booted simulator UDID (host-side; no sandbox in the way).
SIM_ID=$(xcrun simctl list devices booted | awk '/Booted/ {print $(NF-1); exit}' | tr -d '()')

# Drive the bridge from the host. The simulator's CoreSimulatorService
# accepts the openurl XPC call and forwards it into the app.
xcrun simctl openurl "$SIM_ID" "vreader-debug://page?dir=next"

# Read assertion state back from the app container — also host-side.
DATA=$(xcrun simctl get_app_container "$SIM_ID" com.elialbert.shpindle data)
cat "$DATA/Library/Caches/DebugBridge/state.json"
```

### In-runner via `VerificationDebugBridgeHelper.openURL(...)` — DOES NOT WORK (bug #1054)

Calling `xcrun simctl openurl` from **inside** an XCUITest binary (e.g. via `VerificationDebugBridgeHelper.openURL(...)`) exits 72 with stderr:

```
Failed to load CoreSimulatorService — running with a sandbox profile
NSPOSIXErrorDomain code 61 ("Connection refused")
```

The XCUITest runner sandbox does not have a path to the host's `CoreSimulatorService` XPC endpoint, so the URL never reaches the simulator host and the app never sees it. This is **structural to the XCUITest sandbox** — it is not a vreader-specific bug and there is no flag to flip. The bridge URL handlers themselves work; they just cannot be reached from inside the runner.

This bit the F#11 / F#64 verification XCUITest modernization (PR #1053, GH #1049) when the new `vreader-debug://highlight?...` command was assumed callable in-runner — see bug #240 / bug #242 in `docs/bugs.md`.

### `XCTSkipUnless(bridgeReachable())` — the in-runner workaround (PR #1053)

When an XCUITest needs to assert something the bridge produces but the bridge can't be reached from inside the runner, the runner probes reachability up front and skips with an explicit reason:

```swift
// Inside an XCUITest method that depends on a vreader-debug:// URL.
let bridge = VerificationDebugBridgeHelper(app: app)
try XCTSkipUnless(
    bridge.bridgeReachable(),
    "vreader-debug:// is unreachable from the XCUITest runner sandbox " +
    "(NSPOSIX 61). HOST-driven verification covers this assertion via " +
    "the bash driver in dev-docs/verification/..."
)
```

This preserves the regression net that the XCUITest provides for any non-bridge-dependent gate (e.g. accessibility identifiers, layout, navigation) while letting the host-driven layer carry the bridge-dependent assertions.

**Choosing between the two paths**: if the assertion needs CoreSimulator (open a URL, write to the app container), use the HOST-driven path. If it's a UI / AX / layout assertion, the XCUITest in-runner path is fine. If it's both, do the bridge driving from the host driver and let the XCUITest assert only on what's observable through XCUITest's own API.

## Output files

All output lives in the app container at `Library/Caches/DebugBridge/`. Read from the host via:

```bash
DATA=$(xcrun simctl get_app_container <udid> com.elialbert.shpindle data)
cat "$DATA/Library/Caches/DebugBridge/<file>"
```

### `snapshot` → `<dest>`

```json
{
  "schemaVersion": 4,
  "ts": "2026-12-07T11:51:48Z",
  "currentBookId": "epub:426d…:4270",
  "format": "epub",
  "position": null,
  "selection": null,
  "theme": "paper",
  "fontSize": 17,
  "highlightCount": 0,
  "renderPhase": "idle",
  "ttsState": "idle",
  "lastError": null,
  "partial": ["selection", "settingsProvenance", "position", "ttsOffsetUTF16"]
}
```

- Sorted keys, pretty-printed, explicit `null` for nil.
- `schemaVersion`: bump on field add/remove/semantics-change. Pin a known version in CI.
- `partial`: field names whose nil value means "not available", not "empty". `position` is not reported for EPUB; use `eval` or a screenshot.
- `lastError`: stable category prefix, not Swift enum spelling. See "Error codes" below.

### `settle` → `ready-<token>.json`

Happy path:

```json
{
  "fingerprintKey": "epub:426d…:4270",
  "format": "epub",
  "position": null,
  "token": "demo",
  "ts": "2026-05-02T12:58:58Z"
}
```

Timeout path:

```json
{
  "fingerprintKey": "...",
  "format": "...",
  "position": null,
  "token": "demo",
  "ts": "...",
  "error": "settle timeout",
  "phase": "unknown"
}
```

### `eval` → `eval-<bridge>.json`

Always written, even on error. `result` is the raw JSON value returned by the JS expression, not a string-encoded JSON.

Happy path:

```json
{
  "bridge": "doc",
  "fingerprintKey": "...",
  "format": "epub",
  "result": 3,
  "ts": "..."
}
```

Error path:

```json
{
  "bridge": "doc",
  "fingerprintKey": "...",
  "format": "pdf",
  "error": "eval unsupported for format: pdf",
  "ts": "..."
}
```

## Error codes

Error reporting comes in two flavors:

**`snapshot.lastError`** uses stable `category.kind: detail` strings produced by `DebugBridge.stableErrorMessage`. Pin on the prefix, not the detail:

| Prefix                                      | Meaning                                        |
| ------------------------------------------- | ---------------------------------------------- |
| `parse.invalidScheme`                       | URL scheme isn't `vreader-debug`               |
| `parse.unknownCommand: <host>`              | Host isn't a known command name                |
| `parse.missingParam: <name>`                | Required parameter absent or empty             |
| `parse.invalidParam: <name> (<reason>)`     | Parameter failed validation                    |
| `bridge.unknownFixture: <name>`             | `seed` got a name not in the catalog           |
| `bridge.fixtureResourceMissing: <basename>` | Catalog entry exists but bundle file is absent |
| `bridge.notImplemented: <command>`          | Path not wired                                 |
| `bridge.bookNotFound: <bookId>`             | `open` received an unknown fingerprint key     |
| `bridge.noActiveReader`                     | `eval` ran with no reader presented (NOT `settle` — see below) |
| `bridge.settleTimeout`                      | `settle` gave up after 30s                     |
| `bridge.evalUnsupported: <format>`          | Active reader doesn't support JS eval          |
| `bridge.evalFailed: <msg>`                  | JS execution threw                             |

**`error`**\*\* field in ****`ready-<token>.json`**** and \*\***`eval-<bridge>.json`** is currently a plain English string written directly by the handler. **Do not pin assertions on these strings** — they may change. Possible values today:

| File                 | Possible `error` values                                                                |
| -------------------- | -------------------------------------------------------------------------------------- |
| `ready-<token>.json` | `"settle timeout"` (with `phase: "unknown"`), `"no active reader"` (bug #125 — also with `phase: "unknown"`; probe-shaped fields `fingerprintKey`/`format`/`position` are absent on this path), `"webview not registered"` (bug #250 — EPUB/AZW3 probe settled but format-specific WebView slot is empty or stale-token at the registry; downstream `eval` / `highlight-create` would fail) |
| `eval-<bridge>.json` | `"no active reader"`, `"eval unsupported for format: <fmt>"`, raw JS error description |

For `settle` specifically: the no-active-reader case is reported via the sentinel file (`error: "no active reader"`), NOT via `snapshot.lastError`. `settle` does not throw on this path, so the bridge's `lastError` stays clear. Verification harnesses must poll `ready-<token>.json` regardless of reader state.

For `eval` and the rest of the failure space, assert on the snapshot's `lastError` after running the failing command — it uses the stable prefixes and is the recommended assertion surface.

## Architecture

```
xcrun simctl openurl
        │
        ▼
.onOpenURL (VReaderApp, #if DEBUG only)
        │
        ▼
DebugBridge.handle(url)        ← serializes commands; records lastError
        │
        ▼
DebugCommand.parse(url)         ← path/scheme/param validation
        │
        ▼
RealDebugBridgeContext           ← real handlers
        ├─ persistence (PersistenceActor)        for reset/seed/open/snapshot
        ├─ importer (BookImporting)              for seed
        ├─ ReaderSettingsStore (UserDefaults)    for theme
        └─ DebugReaderRegistry.shared            for settle/eval/snapshot
                │
                ▼
        DebugReaderProbe (weak ref)              ← ReaderContainerView
                                                    registers on .onAppear
```

### Active-reader registry

`DebugReaderRegistry.shared` holds a weak reference to the currently-presented reader. `ReaderContainerView` creates a `DebugReaderProbeAdapter` in `@State`, registers on `.onAppear`, unregisters on `.onDisappear`.

The probe protocol exposes:

- `fingerprintKey: String`
- `format: String`
- `currentPositionString: String?`
- `func awaitSettle(timeout:) async throws`
- `func evaluateJavaScript(_:) async throws -> Data` (raw JSON bytes)

## Acceptance gate

`scripts/verify-release-no-debugbridge.sh` checks:

1. `Info.plist` does not declare the `vreader-debug` URL scheme.
2. No `DebugFixtures` directory in the bundle.
3. No catalog fixture filenames in the bundle.
4. No DebugBridge-named files in the bundle.
5. No DebugBridge-related strings in bundle resources.
6. No DebugBridge-related strings in the main binary.

Run after a Release build:

```bash
xcodebuild build -configuration Release -derivedDataPath /tmp/vreader-release-build
./scripts/verify-release-no-debugbridge.sh
```

Exits 0 only if all six checks pass.

`scripts/verify-debug-has-debugbridge.sh` is the inverse for Debug builds: confirms the URL scheme is wired into the Info.plist of the freshest Debug build. Catches regressions of bug #121 (DebugBridge.plist orphaned from Info.plist).

`xcodegen generate` runs `scripts/make-debug-plist.py`, which merges `DebugBridge.plist` into a generated `Info-Debug.plist` used only by the Debug configuration. Re-run xcodegen after editing either input.

## iOS scheme-approval prompt (bug #123)

When `simctl openurl` (running as `CoreSimulatorBridge`) opens `vreader-debug://` on a simulator that has no prior approval entry, iOS LaunchServices presents a one-shot **"Open in 'vreader'?"** alert from `lsd`. The alert is the standard third-party scheme-approval prompt. Until someone taps **Open**, the URL is held by `lsd` and never reaches `.onOpenURL` — `simctl openurl` exits 0 because LaunchServices accepted the request, not because the app received it.

After approval, the grant is persisted in:

```
~/Library/Developer/CoreSimulator/Devices/<UDID>/data/Library/Preferences/com.apple.launchservices.schemeapproval.plist
```

with key:

```
"com.apple.CoreSimulator.CoreSimulatorBridge-->vreader-debug" = com.elialbert.shpindle
```

The key tells you the exact scope of the approval: source app `CoreSimulatorBridge` opening the `vreader-debug` scheme on this simulator. Other source apps (e.g. another iOS app calling `UIApplication.open`) would have their own approval entries. The grant survives reinstalls of the app bundle. It does *not* survive `simctl erase`.

For automated verification (no human to tap **Open**), pre-grant the approval before the first `openurl`:

```bash
scripts/grant-debug-scheme-approval.sh         # uses booted device
scripts/grant-debug-scheme-approval.sh <UDID>  # specific device
```

The script writes the plist entry directly. Idempotent — safe to run on every harness setup.

In practice the prompt only appears on a freshly-erased simulator, because `lsd` retains the approval across plist edits, lsd restarts, and app reinstalls. The grant script is defense-in-depth: cheap to run, prevents the rare case where the harness lands on a fresh simulator and would otherwise hang on the first command.

## Adding a new fixture

1. Drop the file in `vreader/Resources/DebugFixtures/<name>.<ext>`. The folder is bundled as a whole in Debug and excluded from Release.
2. Add a row to `DebugFixtureCatalog.entries`.
3. `test_all_entriesResolveInTheTestBundle` should pass without modification.
4. Re-run `scripts/verify-release-no-debugbridge.sh` to confirm the fixture stays out of Release.

## File reference

| File | Purpose |
| ---- | ------- |
| `vreader/Services/DebugBridge/DebugBridge.swift` | Orchestrator: parse, dispatch, `lastError` |
| `vreader/Services/DebugBridge/DebugCommand.swift` | URL grammar and parameter validation |
| `vreader/Services/DebugBridge/RealDebugBridgeContext*.swift` | Command handlers |
| `vreader/Services/DebugBridge/DebugSnapshot.swift` | JSON shape for `snapshot` |
| `vreader/Services/DebugBridge/DebugReaderRegistry*.swift` | Active-reader registry and probe protocol |
| `vreader/Services/DebugBridge/DebugReaderProbeAdapter.swift` | Default probe |
| `vreader/Services/DebugBridge/ReadiumDebugProbe.swift` | EPUB probe |
| `vreader/Services/DebugBridge/DebugBridgeNotifications.swift` | DEBUG-only notification names |
| `vreader/Services/DebugBridge/DebugFixtureCatalog.swift` | Fixture name to bundle resource map |
| `vreader/SupportingFiles/DebugBridge.plist` | URL-scheme fragment (Debug only) |
| `vreader/Resources/DebugFixtures/` | Bundled fixture books (Debug only) |
| `scripts/make-debug-plist.py` | Builds `Info-Debug.plist` |
| `scripts/verify-release-no-debugbridge.sh` | Release-build acceptance gate |
