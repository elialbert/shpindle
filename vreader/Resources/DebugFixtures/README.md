# DebugFixtures — provenance and licensing

These fixtures are bundled into Debug builds only (the Run Script in
`project.yml`'s `targets.vreader.preBuildScripts` excludes them from
Release). They drive `vreader-debug://seed?fixture=<name>` for
deterministic on-device test setup.

| Fixture | Source | Variant | Bytes (file) | Bytes (uncompressed) | License | Retrieval |
|---|---|---|---:|---:|---|---|
| `war-and-peace.txt` | hand-authored synthetic | n/a | 1,708 | 1,708 | Project-internal | n/a |
| `mini-epub3.epub` | hand-authored synthetic (3 paragraphs, EPUB 3.x) | n/a | 2,198 | 2,198 | Project-internal | n/a |
| `mini-markdown.md` | hand-authored synthetic Markdown (feature #70 cross-format calibration) | n/a | 925 | 925 | Project-internal | n/a |
| `multi-chapter-epub.epub` | hand-authored synthetic (4 chapters × 40 paragraphs, viewport-tall, EPUB 3.x) — feature #71 continuous-scroll navigation harness (Bug #273) | n/a | 4,270 | 52,662 | Project-internal | n/a |
| `multi-page-pdf.pdf` | synthetic text-layer PDF generated via `cupsfilter` (6 pages, selectable text) — feature #17 PDF render/theme harness | PDF 1.3, 6 pages | 23,685 | 23,685 | Project-internal | n/a |

## Adding a new fixture

1. Drop the file in this directory (any extension; the rsync is wholesale).
2. Add a row to `vreader/Services/DebugBridge/DebugFixtureCatalog.swift`'s
   `entries` array.
3. Add a row to the table above with provenance + licensing.
4. Update `DebugFixtureCatalogTests` (set assertion + per-fixture test).
5. The bundle-existence test
   (`test_all_entriesResolveInTheTestBundle`) catches catalog/bundle drift.
