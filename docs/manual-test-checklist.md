# Manual Test Checklist

Run on a simulator or physical iPhone. Check off as verified. For simulator flows,
prefer the DebugBridge scripts (`scripts/verify-*-debugbridge.sh`) and the
`Verification` and `ReaderRender` test plans; this list covers what they don't.

Formats: EPUB and PDF. Kindle files are uploaded to Shpindex on import and
converted there.

---

## Library

- [ ] Sort order persists across app restart
- [ ] Grid/list view mode persists across restart
- [ ] Long-press book → Set Cover → pick photo → cover appears
- [ ] Long-press book → Remove Cover → reverts to the default cover
- [ ] Long-press book → Info sheet shows metadata
- [ ] Long-press book → Share works
- [ ] EPUB cover extracted and shown on import
- [ ] Books without covers show a generated cover
- [ ] Delete book → cover file removed from disk
- [ ] Create collection → add books → collection appears; tag filter and series grouping work
- [ ] Sort button opens the sort menu from anywhere in its 44x44 pt area

## Reader — Chrome & Navigation

- [ ] Tap center toggles the top and bottom chrome without shifting content
- [ ] Top bar sits below the Dynamic Island and matches the bottom bar
- [ ] Reading progress scrubber is visible and draggable
- [ ] Bookmark button gives haptic feedback and saves a bookmark
- [ ] Back returns to the library with its toolbar visible
- [ ] Tap zones turn pages in paged layout; page-turn animations (slide/cover/none) work

## Reader — TOC

- [ ] EPUB 2 (toc.ncx) and EPUB 3 (nav) show real chapter titles
- [ ] TOC entries show indentation by level
- [ ] Tap a TOC entry → navigates to the right position

## Reader — Highlights, Notes & Ink

- [ ] EPUB: select text → highlight and add note
- [ ] PDF: select text → highlight
- [ ] Highlights are visible after closing and reopening the book
- [ ] Delete a highlight from the panel → it clears in the reader
- [ ] Export annotations → Markdown/JSON file; import restores them
- [ ] Ink: draw on an EPUB page and a PDF page; strokes persist and stay in place on re-layout
- [ ] Teammate highlights show read-only

## Reader — Dictionary

- [ ] Select word → Define → system dictionary sheet

## Reader — TTS

- [ ] Tap speaker icon → TTS starts reading aloud
- [ ] Control bar: play/pause, stop, speed
- [ ] Starting leaves the page where it is; the spoken sentence is underlined
- [ ] Reader follows the spoken sentence (one page turn as speech reaches the next page)
- [ ] Stop leaves the page where reading reached and removes the underline
- [ ] Stop TTS → bottom bar reappears
- [ ] TTS button hidden for PDF

## Reader — Settings

- [ ] Typography (font, size, spacing) and theme changes apply; position is preserved
- [ ] Per-book settings only affect that book
- [ ] Tap-zone configuration applies
- [ ] Theme background image: pick photo, adjust opacity

## Reader — Search

- [ ] Results show the query terms highlighted
- [ ] Tap a result → navigates to the location with the match highlighted
- [ ] Second open of the same book skips indexing

## Shpindex

- [ ] Sign in and out from Settings
- [ ] Reading position syncs between devices; the Go/Stay offer appears when another device is ahead
- [ ] Highlights and ink sync
- [ ] Browse the Shpindex library and download a book
- [ ] Importing a Kindle file uploads it to Shpindex and shows the "needs Shpindex" notice until the EPUB arrives

---

## Regression Checklist

After any code change, verify these critical paths still work:

1. **Library loads**: books appear with covers
2. **Book opens**: tap any book, the reader loads without crash or hang
3. **Chrome toggle**: tap center, chrome appears/disappears without content shift
4. **Search works**: open search, type a query, results appear, tap navigates
5. **Bookmarks**: tap the bookmark icon, feel haptic, bookmark appears in the panel
6. **Back navigation**: back arrow returns to the library
7. **Import**: tap +, select a file, the book appears with the right title and cover
8. **Delete**: long-press a book, Delete, confirm, the book is removed
