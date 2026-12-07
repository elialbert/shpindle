---
id: 0012
title: Remove the legacy WKWebView EPUB engine
owner: claude (coordinator t1b)
depends-on: 0001
branch: task/0012-remove-legacy-epub-engine
---

# 0012 — Remove the legacy WKWebView EPUB engine

Follow-up to 0001. With scroll mode gone, the old WKWebView EPUB engine
remains only as the paged fallback when the `readiumEPUBEngine` flag is off
(it defaults to on).

## Wanted

Delete the legacy engine and the `readiumEPUBEngine` flag, so EPUB is
Readium-only. Saved positions that only the legacy engine understands must
open gracefully (chapter start, or the nearest equivalent) and never crash.
It's roughly 10k lines across about 100 files plus tests (0001's estimate).

## Done when

The app builds, the full unit test suite passes, and an EPUB that had a
legacy-engine position opens without a crash.
