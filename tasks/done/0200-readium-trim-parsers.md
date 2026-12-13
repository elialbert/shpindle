---
id: 0200
title: Trim unused Readium parsers, services and the PDF/HTTP open path (~8,000 lines, last Readium warning)
owner: claude (coordinator t1b)
branch: task/0200-readium-trim-parsers
depends-on: 0181
difficulty: Sonnet (mechanical deletion, compile-driven)
---

# 0200 — Trim the Readium parsers and services the app never uses

## Why
0181 audit follow-ups F2 + F3 (logs/vreader-0181-report.md). The app hands only EPUBs to Readium (PDFs use PDFKit), but Readium still builds a PDF document factory and HTTP client on every open, and ships parsers/services nothing calls. The last Readium build warning (`Shared/Toolkit/PDF/PDFDocumentService.swift:85`) lives on that dead path.

## Do
- Open path: in `ReadiumEPUBReaderViewModel.swift` (~136-142) build `AssetRetriever(formatSniffer:resourceFactory: FileResourceFactory(), archiveOpener: DefaultArchiveOpener())`; drop `PDFParser` from `DefaultPublicationParser`; keep `PDFFormatSniffer` so a PDF gets a clean "not supported" error; drop the deprecated `httpServer:` navigator init. Update `ReadiumOpenSmokeTests`.
- Remove `Streamer/Parser/PDF`, `Shared/Toolkit/PDF`, `Shared/Toolkit/HTTP` (keep `HTTPError`/`HTTPProblemDetails`, used by `ReadError`).
- Remove `Streamer/Parser/Audio`, `Parser/Image`, `Parser/Readium` (WebPub), `Parser/PDF/Services/LCPDF*`, `Parser/EPUB/SMIL` (move `SMILParser.parseClockValue` into the EPUB parser); drop `DefaultPublicationParser.swift` lines 22-24.
- Shared: `GuidedNavigation`, the Content service (keep `Content.swift`: the image viewer uses `ImageContentElement`/`SVGContentElement`), `Services/Search` + `ResourceContentExtractor`, `Services/Cover` + `UIImage` ext, the OPDS/RWPM/LCPL/RAR/RPF/ZAB/Comic sniffers. Edit `PublicationServicesBuilder`, the parser factories and `DefaultFormatSniffer`.
- If ReadiumShared no longer needs SwiftSoup, drop the dependency (and its notice).
- Log every edit in `Readium/SHPINDLE.md`.

## Acceptance
- [ ] Debug and Release build clean; Readium warnings 1 → 0.
- [ ] Fast + ReaderIntegration + ReaderRender green; EPUB open, PDF open (PDFKit) unchanged.
- [ ] Report lines/files removed and app size delta.
