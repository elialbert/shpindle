---
id: 0005
title: Table of contents fallback from the in-book contents page
owner: codex
depends-on: PR #2 (fork setup)
branch: task/0005-toc-fallback
---

# 0005 — Table of contents fallback from the in-book contents page

## Problem

Some EPUBs have no table of contents of their own (an empty nav document or
NCX), so the app's TOC is empty. Such books often include a "Contents"
page in the text with working chapter links.

## Wanted

When the publication's TOC is empty, build one, in this order:
1. From an in-book contents page: a spine document whose links point mostly
   to other spine items (title "Contents" or "Table of Contents", or a high
   link density). Use the link texts and targets.
2. Otherwise from headings (`h1`/`h2`) at the start of spine documents.
3. Otherwise from the spine, one entry per document.

The generated TOC works everywhere the TOC is used: the TOC sheet, the
chapter shown on the progress slider, and jump to chapter.

## Done when

Unit tests cover each fallback level with small synthetic EPUBs built in the
test. In the simulator, a book without a TOC shows chapter entries that
navigate.
