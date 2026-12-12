# DebugFixtures — provenance and licensing

These fixtures are bundled into Debug builds only (this folder is a folder
reference that Release drops via `EXCLUDED_SOURCE_FILE_NAMES`). They drive `shpindle-debug://seed?fixture=<name>` for
deterministic on-device test setup.

| Fixture | Source | Variant | Bytes (file) | Bytes (uncompressed) | License | Retrieval |
|---|---|---|---:|---:|---|---|
| `mini-epub3.epub` | hand-authored synthetic (3 paragraphs, EPUB 3.x) | n/a | 2,198 | 2,198 | Project-internal | n/a |
| `image-viewer.epub` | synthetic EPUB 3 with a generated landscape PNG and an image link, used by the `--image-viewer-fixture` UI-test seed | n/a | 6,474 | 7,116 | Project-internal | n/a |
| `multi-chapter-epub.epub` | hand-authored synthetic (4 chapters × 40 paragraphs, viewport-tall, EPUB 3.x) — feature #71 continuous-scroll navigation harness (Bug #273) | n/a | 4,270 | 52,662 | Project-internal | n/a |
| `long-chapter.epub` | hand-authored synthetic (`multi-chapter-epub` with 240 paragraphs in chapter 1, EPUB 3.x) — task 0047 reopen-page tests; not in the DebugBridge catalog | n/a | 5,575 | n/a | Project-internal | n/a |
| `reader-render.epub` | synthetic EPUB 3 (240 one-line paragraphs, a generated PNG, an internal link to an appendix) — task 0051 render harness, seeded by `--seed-reader-render`; not in the DebugBridge catalog | n/a | 3,760 | n/a | Project-internal | n/a |
| `reader-render-uneven.epub` | synthetic EPUB 3 (200 one-line paragraphs, a page-tall plate after each of the first 30) — task 0126 read-aloud follow test, seeded by `--seed-reader-render --render-book=uneven`; built by `scripts/make-read-aloud-fixtures.py`; not in the DebugBridge catalog | n/a | 2,830 | n/a | Project-internal | n/a |
| `reader-render-rtl.epub` | synthetic EPUB 3 (240 Hebrew one-line paragraphs, `page-progression-direction="rtl"`) — task 0126 read-aloud start test, seeded by `--seed-reader-render --render-book=rtl`; built by `scripts/make-read-aloud-fixtures.py`; not in the DebugBridge catalog | n/a | 2,904 | n/a | Project-internal | n/a |
| `multi-page-pdf.pdf` | synthetic text-layer PDF generated via `cupsfilter` (6 pages, selectable text) — feature #17 PDF render/theme harness | PDF 1.3, 6 pages | 23,685 | 23,685 | Project-internal | n/a |

## Adding a new fixture

1. Drop the file in this directory (any extension; the whole folder is copied).
2. Add a row to `Shpindle/Services/DebugBridge/DebugFixtureCatalog.swift`'s
   `entries` array.
3. Add a row to the table above with provenance + licensing.
4. Update `DebugFixtureCatalogTests` (set assertion + per-fixture test).
5. The bundle-existence test
   (`test_all_entriesResolveInTheTestBundle`) catches catalog/bundle drift.
