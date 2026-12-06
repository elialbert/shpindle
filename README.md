<p align="center">
  <img src="docs/icon.png" width="120" alt="Shpindle app icon">
</p>

# Shpindle

**Shpindle** ([elialbert/shpindle](https://github.com/elialbert/shpindle)) is Eli Albert's fork of [lllyys/vreader](https://github.com/lllyys/vreader): a calm EPUB reader for iPhone, paged Readium mode only, with no AI and no telemetry.

## Status

This repository is public, but Shpindle is designed mainly for Eli's personal use right now. It is not on the App Store, and features may change or disappear.

## Paired with Shpindex

Shpindle is meant to be paired with [Shpindex](https://github.com/elialbert/shpindex), a self-hosted sync server. The plan is for your books, reading positions, highlights, and notes to live on a server you control — with no vendor account — so your position follows you between devices and a household can share a library.

The app's Shpindex sync client is **not built yet** (planned). Reading is offline-first and does not depend on the server.

## Credits & License

All credit for the original app goes to [lllyys/vreader](https://github.com/lllyys/vreader). See [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for license terms, and [AGENTS.md](AGENTS.md) for agent working rules in this fork.

---

## Upstream VReader README

The content below is preserved from upstream [lllyys/vreader](https://github.com/lllyys/vreader) and describes upstream's feature set.

**Built entirely by AI — coded, tested, and debugged by AI agents. Human-directed.**

An iOS reader for EPUB, AZW3/MOBI (Kindle), PDF, TXT, and Markdown — built entirely by AI coding agents, with Swift 6, SwiftUI, and SwiftData.

## About

VReader is a modern reading app designed for iPhone and iPad, built entirely by AI coding agents (Claude Code + Codex CLI) with human direction on requirements and testing. It supports EPUB, AZW3/MOBI (Kindle), PDF, TXT, and Markdown with annotations, full-text search, TTS, book source scraping, and WebDAV backup.

> **Android port (in progress).** Per [ADR-0001](docs/decisions/0001-android-port-strategy.md), vreader is becoming **two independently-shippable native apps** — the iOS app (Swift, repo root) and a native Android app (Kotlin + Jetpack Compose, under `android/`) — that share identity / library / backup contracts (`contracts/`), not a cross-platform rewrite. Foundation phases (#103 path-scoped automation, #104/#105 identity + reader spikes — verified, #107 dev-loop tooling) are done; the Android app (#106) has shipped its foundation-bar **plumbing** (`android/v0.1.0`–`v0.1.4`): the Compose app shell, the shared `:identity` module (conformance-proven against iOS), Room persistence, EPUB import (SAF → app-private storage → local-artifact fingerprint), and the resume bridge. Its **user-visible surfaces** (Library list #1744, EPUB reader host #1745) are design-gated under rule 51 and resume once their `claude.ai/design` bundles land. See [`docs/architecture.md`](docs/architecture.md#android-app-android--feature-106-foundation-bar) and the [iOS↔Android parity ledger](docs/parity/README.md). The dev workflow (`scripts/run-android-tests.sh`, the platform classifier, `/fix-issue`/`/feature-workflow` routing) is Android-aware.

## Screens

VReader's v2 visual identity — a reading-focused design system with a Source Serif / Inter type pairing, an oxblood accent, and five page themes (Paper, Sepia, Dark, OLED, Photo).

<table>
  <tr>
    <td align="center"><img src="docs/screenshots/library.png" width="230" alt="Library"></td>
    <td align="center"><img src="docs/screenshots/reader.png" width="230" alt="Reading view"></td>
    <td align="center"><img src="docs/screenshots/settings.png" width="230" alt="Display settings"></td>
  </tr>
  <tr>
    <td align="center">Library</td>
    <td align="center">Reading</td>
    <td align="center">Settings</td>
  </tr>
</table>

## Highlights

What sets VReader apart from a conventional e-reader:

1. **WebDAV materializing restore** — back up books, annotations, reading positions and reading history to any WebDAV server and restore on a fresh device. 

## Features

### Reading

- **Multi-format** — EPUB, AZW3/MOBI (Kindle), PDF, TXT, Markdown in a single app
- **AZW3/MOBI** — Kindle books via [Foliate-js](https://github.com/johnfactotum/foliate-js) engine (DRM-free only)
- **Per-format native rendering** — each format renders with a purpose-built native engine (UIKit / WebView bridges), selected automatically — no rendering-mode toggle to configure
- **Reading position** — Auto-saves scroll position, survives app kills and relaunches
- **CJK encoding** — Auto-detect GBK, Big5, Shift-JIS, EUC-KR (8KB sample-based)
- **Large file support** — Chunked UITableView for TXT files >500K characters
- **Paginated mode** — CSS columns (EPUB), TextKit containers (TXT/MD), PDFKit pages
- **Continuous cross-chapter scroll** — EPUB scroll layout flows past a chapter's end straight into the next (lazy ±1-chapter window stitched into one document); AZW3/MOBI scroll mode does the same via a K=3 windowed multi-section surface inside the Foliate engine (feature #73) — no manual chapter tap, no boundary jump
- **Page turn animations** — Slide, cover-flip, or instant
- **Auto page turning** — Timer-based advancement with configurable interval

### Annotations

- **Bookmarks, highlights, notes** — Full CRUD for TXT/MD/PDF/EPUB; AZW3 in progress
- **EPUB highlights** — CSS Highlight API with JS bridge + buffered delivery
- **AZW3 highlights** — Selection capture + CFI anchoring shipped; overlay restoration deferred to WI-7
- **PDF highlights** — PDFAnnotation-based with selection detection
- **TXT/MD highlights** — NSAttributedString with persistent rendering
- **Tap-to-preview notes** — Tapping an annotated highlight shows its note inline (read-only preview) across all five formats; a long-press opens the edit/delete menu on TXT/MD/PDF
- **Export/import** — Markdown + JSON export, VReader JSON round-trip import

### Search & Navigation

- **Full-text search** — SQLite FTS5 with CJK tokenization, persistent index
- **Reading progress bar** — Draggable scrubber (continuous, page-based, chapter-based)
- **Table of contents** — EPUB nav/NCX, PDF outline, TXT auto-detection (25 Legado rules), MD headings; a **filter field** narrows the chapter list by title as you type (case-insensitive, diacritic-folded, CJK substring), so long-TOC books stay navigable
- **Dictionary** — System dictionary lookup on text selection


### Library

- **Grid/list view** — Persistent sort order and view mode
- **Cover art** — Auto-extracted from EPUB and AZW3 metadata
- **Collections** — Tags, series, custom groups
- **Custom covers** — Set from photo library
- **Context menu** — Info, share, set cover, delete
- **OPDS catalog** — Browse and download from OPDS 1.2 feeds
- **Book sources** — Legado-compatible rule engine for web novel scraping

### Text Processing

- **TTS** — System (AVSpeechSynthesizer) + cloud HTTP TTS with playback controls; all five formats, including AZW3/MOBI (whole-book text extracted from the Foliate engine)
- **TTS sentence highlight** — NLTokenizer-based sentence detection synced to speech position (TXT/MD)
- **TTS auto-scroll** — Text view follows speech position in real-time (TXT/MD)
- **Simp/Trad Chinese** — Toggle conversion via ICU (live re-apply without reloading)
- **Content replacement** — Regex rules for text cleanup (live re-apply via source text storage)
- **Reading time tracking** — Per-book session stats and speed calculations; the reader's bottom-chrome metrics label tap-cycles page ↔ time readouts ("12m read · 6h 40m total", choice persisted per book) and Book details carries the always-on Reading time rows (total · this session · average)

### Sync & Backup

- **WebDAV backup** — Archive to any WebDAV server (Nutstore compatible) — books, annotations, reading positions, reading history all round-trip and restore on a fresh device. For a self-hosted Mac setup with iCloud Drive sync, see [`lllyys/vreader-webdav-host`](https://github.com/lllyys/vreader-webdav-host). Tailscale-fronted servers work over plain HTTP; if the Test Connection returns `502` while `localhost` succeeds, your Mac's system HTTP proxy is intercepting Tailscale traffic — add `*.ts.net` and `100.64.0.0/10` to its bypass list.
- **Per-book settings** — Font, theme, spacing overrides per book (JSON-persisted)
- **Theme backgrounds** — Custom background images via PhotosPicker with per-theme opacity
- **Diagnostics** — Settings → Support → Diagnostics shows the current session's app log (errors + key events) with level and category chip filters; a share button exports the log as a `.txt` for bug reports. Capture is always on (OSLog, subsystem `com.vreader.app`); secrets, tokens, and file paths are scrubbed before anything leaves the app (feature #96)

### Developer Tools (DEBUG-only)

- **DebugBridge** — `vreader-debug://` URL scheme for autonomous testing. Drives the app from outside via `xcrun simctl openurl`: reset library, seed fixtures, set theme, open books, snapshot state to JSON. Compiled out of Release builds. Reference: [`docs/subsystems/debug-bridge.md`](docs/subsystems/debug-bridge.md)
- **`scripts/sim-tap.sh`** — CU-free gesture driver for the booted Simulator, built on [idb](https://github.com/facebook/idb). Taps by accessibility label or point, swipes, launches apps by bundle id, dumps the on-screen element tree, and screenshots — without the computer-use MCP server (which can't target the Xcode-nested Simulator). Pairs with DebugBridge for verification flows (preference order: DebugBridge command → XCUITest → idb). Requires `brew install facebook/fb/idb-companion` + `pip3 install --user fb-idb`. Reference: [`docs/subsystems/sim-gesture-driver.md`](docs/subsystems/sim-gesture-driver.md)
- **`scripts/reserve-id.sh`** — atomic tracker row-ID allocation for `docs/bugs.md` / `docs/features.md` (mkdir-atomic locking via `scripts/lib/lock.sh`; closes the concurrent-session ID race). Part of the feature #130 agent-lane harness.
- **`/dispatch`** — parallel lane orchestrator (feature #130): fans bug fixes / feature WIs out to worktree-isolated implementer subagents on leased simulators (≤2 lanes), then integrates serially (version-at-slot, merge from the lane worktree, per-PR tags). Contract: [`.claude/rules/55-lane-dispatch.md`](.claude/rules/55-lane-dispatch.md); playbook: `.claude/skills/dispatch/SKILL.md`; kill switch: `.claude/state/dispatch-kill`.

## Tech Stack

| Component   | Technology                                                                                      |
| ----------- | ----------------------------------------------------------------------------------------------- |
| UI          | SwiftUI                                                                                         |
| Persistence | SwiftData (SchemaV6)                                                                            |
| EPUB        | [Readium Swift Toolkit](https://github.com/readium/swift-toolkit) navigator (default since #42 WI-14); legacy WKWebView bridge available via override |
| AZW3/MOBI   | [Foliate-js](https://github.com/johnfactotum/foliate-js) in WKWebView (IIFE bundle via esbuild) |
| PDF         | PDFKit + PDFAnnotation for highlights                                                           |
| TXT         | TextKit 1 (UITextView) + chunked UITableView                                                    |
| Markdown    | NSAttributedString rendering via MDParser                                                       |
| Search      | SQLite FTS5 with CJK tokenization                                                               |
| TTS         | AVSpeechSynthesizer + HTTP cloud TTS                                                            |
| Backup      | WebDAV client                                                                                   |
| Encoding    | ICU + heuristic detection (UTF-8/GBK/Big5/Shift-JIS)                                            |
| Concurrency | Swift 6 strict concurrency                                                                      |

## Requirements

- iOS 17.0+
- Xcode 16+
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)

## Getting Started

```bash
# Generate the Xcode project
xcodegen generate

# Open in Xcode
open vreader.xcodeproj
```

Then select a simulator or device and run.

## Architecture

See [`docs/architecture.md`](docs/architecture.md) for the full architecture document.

```
vreader/
├── App/                 # App entry point, SwiftData schema init
├── Models/              # SwiftData models, DocumentFingerprint, Locator
├── ViewModels/          # Library and per-format reader view models
├── Views/
│   ├── Reader/          # Reader container, format bridges, chrome overlay
│   │   └── Annotations/ # TOCSheet, HighlightsSheet, AnnotationsSheetRoute
│   ├── Annotations/     # AddNoteSheet, AnnotationEditSheet
│   └── Settings/        # ReaderSettingsPanel, TTS/WebDAV settings
├── Services/
│   ├── TXT/, EPUB/, MD/ # Format-specific parsing and loading
│   ├── Foliate/         # AZW3/MOBI via Foliate-js (scheme handler, adapters, JS bundle)
│   ├── Search/          # FTS5 indexing, text extraction
│   ├── TTS/            # TTS providers
│   ├── Backup/          # WebDAV client, BackupProvider
│   ├── Sync/            # CloudKit infrastructure (built but not wired — feature #10 WONT DO)
│   ├── DebugBridge/     # DEBUG-only: vreader-debug:// URL scheme + active-reader registry
│   ├── TextMapping/     # Simp/Trad, replacement rules
│   └── Locator/         # Reading position (Readium-inspired)
vreaderTests/            # XCTest unit tests (~90 unit-test methods plus integration suites)
vreaderUITests/          # UI tests (XCUITest)
```

### Key Design Decisions

- **Foliate-js for AZW3/MOBI** — Kindle books are parsed and rendered by [Foliate-js](https://github.com/johnfactotum/foliate-js) running in WKWebView. The entire library is bundled into a single 278KB IIFE via esbuild (WKWebView blocks ES modules on custom schemes). A `WKURLSchemeHandler` serves the JS bundle and book files from a single origin to avoid CORS issues.
- **Multi-renderer architecture** — Each format uses the best tool: Readium Swift Toolkit navigator (EPUB, default since feature #42 — legacy WKWebView bridge still available via override), Foliate-js in WKWebView (AZW3/MOBI), PDFKit (PDF), UITextView (TXT/MD). Shared services (Locator, Highlight, Search, TTS, Position) work across all renderers.
- **CFI-based positions for EPUB/AZW3** — Foliate-js generates EPUB CFI strings for both EPUB and MOBI (fake CFIs for MOBI). These are stored in `Locator.cfi` as the authoritative position, enabling unified persistence and highlight anchoring.
- **TextKit 1 for TXT rendering** — UITextView with `NSLayoutManager` for reliable offset-to-scroll mapping. TextKit 2 has better performance but lacks the `charOffset ↔ scrollOffset` APIs needed for position persistence.
- **Chunked rendering for large files** — Files over 500K UTF-16 code units use a UITableView where each cell renders one \~16K chunk. Only visible cells build attributed strings (LRU cache of 20 chunks).
- **Two-phase scroll restore** — Position restore uses a Phase 1 (t+0.15s) + Phase 2 (t+0.8s) pattern to handle TextKit 1 compatibility mode relayout storms that reset `contentOffset`.
- **`@State` for one-shot values** — Rapidly-mutating `@Observable` properties are never read in SwiftUI body to avoid observation feedback loops. Position restore uses `@State` captured once after `open()`.
- **Background task protection** — `UIApplication.beginBackgroundTask` wraps all critical saves (`close()`, `onBackground()`) to prevent data loss when iOS suspends the process.

## AI-Powered Development

All code, tests, bug fixes, and documentation are produced by AI coding agents. The human role is directing requirements, reporting bugs, and verifying on device.

### Tools

| Tool                                          | Role                                                                |
| --------------------------------------------- | ------------------------------------------------------------------- |
| [Claude Code](https://claude.com/claude-code) | Primary coding agent — implementation, editing, code review, fixes  |
| [Codex CLI](https://github.com/openai/codex)  | Architecture review, auditing, autonomous implementation in sandbox |

### Workflow

The development process follows a gated, multi-agent pipeline:

1. **Plan** — Features are designed as detailed implementation plans with work items, acceptance criteria, and test requirements (`docs/codex-plans/`)
2. **Review** — Plans go through multi-round architecture review via Codex (consistency, completeness, feasibility, ambiguity, risk)
3. **Implement** — Work items are implemented by the implementer agent following TDD (RED-GREEN-REFACTOR)
4. **Audit** — Code is audited across 9 dimensions (correctness, security, concurrency, performance, etc.)
5. **Fix** — Audit findings are fixed and verified in iterative loops until clean
6. **Commit** — Changes are committed only on explicit request after passing all gates

### Agent Rules

Shared rules for all AI agents live in ``:

- **Test-first is mandatory** — Write a failing test before implementing any new behavior
- **Research before building** — Search for established patterns and proven solutions before inventing
- **Edge cases are not optional** — Brainstorm and test: empty input, null values, Unicode/CJK, concurrent access, network failures
- **Keep files under \~300 lines** — Split proactively to maintain readability
- **Keep diffs focused** — No drive-by refactors; only change what's needed

### Configuration

- `.claude/rules/` — Rule files for TDD, UI consistency, design tokens, keyboard shortcuts, version bumping
- `.claude/skills/` — Custom skill definitions (plan-audit, etc.)
- `CLAUDE.md` — Claude Code project instructions
- `AGENTS.md` — Shared instructions for all AI coding agents

## Status

Active development. See [features](docs/features.md) (52 done) and [bugs](docs/bugs.md) (211 fixed) for current state.

## License

MIT
