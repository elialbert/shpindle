---
id: 0251
title: Paragraph indents back by default, keep the book's section gaps, no blank page at chapter end
owner: claude (coordinator t1b)
depends-on: []
branch: task/0251-paragraph-indents-blank-page
---

# 0251 Paragraph indents back, section gaps kept, no blank trailing page

## Why
Eli (2026-12-24), reading *The Devils* (Abercrombie), book sha 4ab4dee3…:
1. "the page i'm on now … fully blank. probably not supposed to be - just an extra, due to layout flow." PositionTrace 21:54-21:57Z: `OPS/xhtml/chapter_059.xhtml`, prog 0.947368 = page 19 of 19, anchor at offset 20839 of 20840 (the last char is whitespace), `top="-"`. Page 18 already ends with the chapter's last line. The XHTML ends cleanly (`…'</p></section></body>`, no trailing elements/breaks/vh). Synced prefs: phone, font 18, paged. Likely cause (unconfirmed): `paragraphSpacing: 0.5` (Mapping.swift:152) becomes `p{margin-bottom:0.5rem !important}` on every paragraph including the last; when the last line lands near the page bottom that margin overflows and WebKit multicol adds an empty column (line-fit leaves little spare room at the bottom).
2. "i can't tell the difference between line breaks and para breaks" and "there are sections inside chapters, where ie the perspective changes. are those really indistinguishable?" The book has no `<br/>` in chapters: every break is `<p class="indented">` (text-indent 1.2em, margin 0). Scene/POV breaks are `<p class="flush_left">` (text-indent 0, **margin-top 1em**); the first paragraph after a chapter head is `flush_left_nsb` (no indent, no margin). Task 0031 (#34, "calmer typography") set `paragraphIndent: 0` / `paragraphSpacing: 0.5` (Mapping.swift:151-152), which strips the indent and appears to override the publisher's 1em section gap, so POV changes look like any paragraph. Eli chose option (a): indents back as the default.

## Do
1. **Confirm the blank page first.** Reproduce on the sim with a fixture that ends a resource with a paragraph whose last line falls at the page bottom (or a JS probe comparing the last element's bottom with `scrollWidth/innerWidth`). Write the failing test before the fix. If the cause is not the trailing margin, fix the real cause and say so in the report.
2. Fix it so the last element(s) in a resource never create an extra empty page (e.g. an injected rule zeroing the trailing margin of the body's last descendants, in `ReadiumReaderCoordinator+Transparency.swift` `setupUserScripts` next to `shpindle-heading-align`), without clipping real content.
3. **The book's own CSS decides (changed 2026-12-24, Eli: "i want this to work for every book. so we probably just need to use the styles the book has? mostly?").** `paragraphIndent` and `paragraphSpacing` are nil for every book, so indents, gaps and section breaks (e.g. `flush_left` margin-top:1em) are the publisher's. No app-chosen indent, no `h1+p` rule. CJK defaults unchanged.
4. **Fallback for books with no cue:** where ordinary body paragraphs compute to zero text-indent AND zero vertical margin, add a small paragraph gap so paragraphs stay distinguishable. Readium CSS must not flatten publisher margins or indents.
5. Telemetry not needed.

## Done when
- A failing-then-passing test for the trailing blank page (ReaderRender or similar), and the existing render tests pass.
- Tests on fixtures: an indented book keeps its indents and shows its `margin-top:1em` section breaks; a margin-spaced book with no indent keeps its margins; a book with no paragraph cue gets the small fallback gap. The blank-page fix holds when the last paragraph has its own bottom margin.
- Fast plan + ReaderRender pass. Report lists the fallback gap value (owner-may-flip) and a phone check (The Devils ch. 59 end, a POV change in a chapter).
