---
id: 0201
title: Drop OpenDyslexic and remaining dead Readium Shared code (DataCompression, accessibility guide strings)
owner: claude (worker vreader-0201)
branch: task/0201-readium-trim-fonts-shared
depends-on: 0181
difficulty: Sonnet (deletion + notice/test edits)
---

# 0201 — Remove the unused OpenDyslexic font and leftover dead Readium Shared code

## Why
0181 audit follow-ups F4 + F5 (logs/vreader-0181-report.md).
- `EPUBNavigatorViewModel.swift:92-116` registers OpenDyslexic (Navigator, 233 KB) on every navigator and Streamer ships another copy (41 KB, `resources: [.copy("Assets")]`, no `Bundle.module` use). The app never selects `.openDyslexic` (it uses Literata). ~274 KB app size plus one font-face per spread.
- ~1,650 lines + 387 strings files of dead Shared code.

## Do
- Remove the OpenDyslexic registration and both font copies; update `Package.swift`, `THIRD_PARTY_NOTICES.md` and `ThirdPartyNoticesTests` if nothing else needs the notice.
- Remove `Streamer/Toolkit/DataCompression.swift` (484 lines; update `THIRD_PARTY_NOTICES.md` and `ThirdPartyNoticesTests.swift:46`).
- Remove `Publication/Accessibility/AccessibilityMetadataDisplayGuide` + generated strings + `Shared/Resources/*/W3C…strings` (drop `resources: [.process("Resources")]`, check the Thorium notice).
- Remove `ControlFlow.throttle`, `CancellableObject`/`MediatorCancellable`, `_Strong` if unreferenced.
- Log edits in `Readium/SHPINDLE.md`. Do not touch `readium-css/fonts/AccessibleDfA.otf` / `iAWriterDuospace-Regular.ttf` (loaded by `ReadiumCSS-before.css`).

## Acceptance
- [x] Debug and Release build clean; Fast + ReaderRender green (fonts/rendering unchanged).
- [x] Report lines removed and app size delta.
