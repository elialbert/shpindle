# Shpindle Architecture

## Overview

Shpindle (a fork of VReader) is a personal iOS e-book reader built with SwiftUI + SwiftData. It reads EPUB (Readium Swift Toolkit) and PDF (PDFKit) and syncs with Shpindex. Kindle files (AZW3/MOBI) are not rendered on device: they are uploaded to Shpindex on import, which converts them to EPUB. Retired formats (`.txt`, `.md`, `.azw3`) stay in `BookFormat` only so old persisted rows still decode; `ReaderEngine.resolve(format:)` maps them to `.unsupported` / `.unsupportedKindle`.

Product scope (see `AGENTS.md`): reading, highlights and notes, ink, TOC, search, on-device TTS, and Shpindex sign-in, position/highlight/ink sync and book download.

## Layers

### App (`Shpindle/App/`)
- `ShpindleApp.swift` builds the SwiftData `ModelContainer` through `ModelContainerFactory`. The current schema is `SchemaV16` (`Models/Migration/`). Every schema change needs a new `SchemaVn` plus a migration test.
- `TestSeeder*` and `ShpindexFixtureServer` seed data and fake the server for UI tests.

### Models (`Shpindle/Models/`)
- SwiftData entities: `Book`, `Highlight`, `Bookmark`, `AnnotationNote`, `ReadingPosition`, `InkAnnotation`, plus Shpindex sync state (`ShpindexPositionState`, `ShpindexAnnotationState`, `ShpindexPositionOffer`).
- Value types: `Locator` / `ShpindleLocator` (universal position), `FormatCapabilities`, `ReaderEngine`, reader themes and typography.

### Library (`Shpindle/Views/Library/`, `LibraryView*.swift`, `ViewModels/LibraryViewModel.swift`)
- Grid/list library with persisted sort, search, continue-reading rail, book info sheet, import, and the Shpindex library browser/download.
- Cover art is a custom image or a generative cover derived from the book's fingerprint.

### Reader (`Shpindle/Views/Reader/`)
- `ReaderContainerView` dispatches by `ReaderEngine`:
  - `.epubReadium` → `ReadiumEPUBHost` (+ extensions) → `ReadiumNavigatorRepresentable` → Readium `EPUBNavigatorViewController`, driven by `ReadiumReaderCoordinator` (+ extensions for restore, highlights, ink layer, line fit, snapshots).
  - `.pdfKit` → `PDFReaderContainerView` → `PDFViewBridge`.
  - `.unsupported` / `.unsupportedKindle` → a notice, no reader.
- Chrome: `ReaderTopChrome`, `ReaderBottomChrome`, `ReaderScrubber`, the More popover, display settings, tap zones.
- Highlights: `HighlightCoordinator` persists through `HighlightPersisting` and paints through a `HighlightRenderer` (`ReadiumDecorationHighlightAdapter` for EPUB, `PDFHighlightRenderer` for PDF). Teammate highlights (read-only) live in `Views/Reader/Team`.
- Ink: `Services/Ink` (models, drawing session, page resolution) and `Views/Reader/Ink`.
- `ReaderRenderRecorder` (DEBUG) logs render events that the `ReaderRender` test plan waits on.
- Cross-component events go through `ReaderNotifications.swift`.

### Services (`Shpindle/Services/`)
- `PersistenceActor` (+ extensions) serialises all SwiftData writes.
- `Import/` and `BookImporter`: file import and annotation import. `Export/`: annotation export (JSON, Markdown).
- `EPUB/`: parsing, TOC fallback, text extraction. `Locator/`: locator building and restore.
- `Search/`: persistent search index, extractors for EPUB and PDF, background indexing.
- `TTS/`: on-device speech (`TTSService`), with Readium follow-along.
- `Ink/Sync/`, `ShpindexLibrary/`, `ShpindexUpload/`: Shpindex account, position/highlight/ink sync, library download, and upload of imported books (including Kindle files for conversion).
- `Diagnostics/`: log store and redaction. `DebugBridge/` (DEBUG only): the `shpindle-debug://` URL handler used by `scripts/verify-*-debugbridge.sh`.

## Testing
- `ShpindleTests` (Swift Testing) and `ShpindleUITests` (XCUITest; `Verification/` holds per-feature acceptance flows).
- Test plans in `TestPlans/`: `Fast` (run before every push), `All`, `Verification`, `ReaderRender` (required before any phone deploy). Run them through `scripts/run-tests.sh --plan <name>`.
- Debug-only code lives behind `#if DEBUG`. `scripts/verify-debug-has-debugbridge.sh` and `verify-release-no-debugbridge.sh` guard that.
