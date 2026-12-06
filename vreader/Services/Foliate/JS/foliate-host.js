// Purpose: Bridge adapter between Foliate-js <foliate-view> and VReader Swift host.
// Exposes window.readerAPI for Swift→JS calls.
// Forwards Foliate-js events to webkit.messageHandlers for JS→Swift communication.

import './view.js'

const view = document.getElementById('view')

// --- Helpers ---

function post(name, detail) {
    try {
        window.webkit?.messageHandlers?.[name]?.postMessage(detail ?? {})
    } catch (e) {
        console.error(`[foliate-host] postMessage "${name}" failed:`, e)
    }
}

function serializeRect(rect) {
    if (!rect) return null
    return { x: rect.x, y: rect.y, width: rect.width, height: rect.height }
}

// --- Event Forwarding ---

view.addEventListener('relocate', e => {
    const d = e.detail
    post('relocate', {
        cfi: d.cfi,
        fraction: d.fraction,
        sectionIndex: d.section?.current ?? 0,
        sectionTotal: d.section?.total ?? 1,
        locationCurrent: d.location?.current ?? 0,
        locationTotal: d.location?.total ?? 1,
        tocLabel: d.tocItem?.label ?? null,
        tocHref: d.tocItem?.href ?? null,
        timeSection: d.time?.section ?? null,
        timeTotal: d.time?.total ?? null,
    })
})

view.addEventListener('load', e => {
    post('section-load', {
        index: e.detail.index,
    })
})

view.addEventListener('create-overlay', e => {
    post('create-overlay', {
        index: e.detail.index,
    })
})

view.addEventListener('draw-annotation', e => {
    // Ask Swift for the annotation style
    const { draw, annotation, doc, range } = e.detail
    const value = annotation.value
    // Default to yellow highlight; Swift can override via addAnnotation options
    const color = annotation.color || 'yellow'
    draw(Overlayer.highlight, { color })
})

view.addEventListener('show-annotation', e => {
    post('annotation-show', {
        value: e.detail.value,
        index: e.detail.index,
    })
})

view.addEventListener('external-link', e => {
    e.preventDefault()
    post('external-link', { href: e.detail.href })
})

// Selection tracking
{
    let selectionTimeout = null
    const handleSelection = (sourceDoc) => {
        clearTimeout(selectionTimeout)
        selectionTimeout = setTimeout(() => {
            const contents = view.renderer?.getContents?.()
            if (!contents?.length) return
            // Feature #73 WI-7: in windowed scrolled mode `getContents()` returns
            // EVERY mounted section, so `contents[0]` is just the lowest-index one
            // — not necessarily the section the user selected in. Prefer the doc
            // that actually FIRED `selectionchange` (Gate-4 M: a stale selection
            // in another mounted iframe could otherwise win); fall back to scanning
            // for any live selection. Single-view mode → the one entry, unchanged.
            const hasLiveSel = c => {
                const s = c?.doc?.getSelection?.()
                return s && !s.isCollapsed && s.rangeCount
            }
            let owner = sourceDoc ? contents.find(c => c.doc === sourceDoc) : null
            if (!owner || !hasLiveSel(owner)) owner = contents.find(hasLiveSel)
            if (!owner) {
                post('selection', { collapsed: true })
                return
            }
            const { doc, index } = owner
            const sel = doc.getSelection()
            if (!sel || sel.isCollapsed || !sel.rangeCount) {
                post('selection', { collapsed: true })
                return
            }
            const range = sel.getRangeAt(0)
            const text = sel.toString().trim()
            if (!text) return
            const cfi = view.getCFI(index, range)
            const rect = range.getBoundingClientRect()
            post('selection', {
                collapsed: false,
                text,
                cfi,
                index,
                rect: serializeRect(rect),
            })
        }, 300)
    }

    // Listen for selection on each loaded section
    view.addEventListener('load', e => {
        const doc = e.detail.doc
        doc.addEventListener('selectionchange', () => handleSelection(doc))
    })
}

// Content tap (chrome toggle + bug #239 side-tap page-turn). The body now
// carries the tap's x-coordinate and the width in *host-viewport* pixels so
// the Swift FoliateSpikeView coordinator can route through
// `ReaderTapZoneRouter` for paged-mode side-tap → next/prev page. Synthetic
// clicks that lack `clientX` post the empty body (`{}`) and fall through to the
// chrome-toggle path.
//
// Bug #108 REOPEN (GH #224): the click `event` fires inside the section's
// iframe document. In paginated mode foliate-js renders the section as a
// multi-column page in an iframe WIDER than the screen and shifts that iframe
// horizontally (`left: -<columnWidth>`) to reveal one column at a time. So
// `event.clientX` is in the iframe's internal coordinate space (0..iframeWidth)
// while `documentElement.clientWidth` is a single column's width. Posting that
// raw pair made `ReaderTapZoneRouter` see `x/w > 2/3` on every right-column
// page and misclassify a center tap as a right-zone next-page — the toolbar
// never toggled. We map the click back to the host viewport via the section's
// `frameElement`: `hostX = clientX + frameRect.left`, `hostW = host window
// innerWidth`. That matches the coordinate space the EPUB content-tap handler
// already uses (EPUB renders in the top-level document, so its clientX/width
// are host-relative to begin with). When there is no host frame (defensive —
// a non-iframe renderer or a cross-origin section we cannot read), we post the
// bare `'tap'` so the tap still toggles chrome (the safe default) rather than
// turning the page on a wrong coordinate.
view.addEventListener('load', e => {
    const doc = e.detail.doc
    doc.addEventListener('click', event => {
        // Bug #287 / GH #1268: a highlight tap (exact OR within the 44pt
        // tolerance) was marked by view.js's capture-phase annotation handler,
        // which already emitted `show-annotation`. Absorb the tap here so it
        // does NOT turn the page or toggle chrome — the popover is the action.
        if (event.__vreaderAnnotationHit) return
        // Ignore link clicks
        if (event.target.closest('a[href]')) return
        // Ignore if text is selected
        const sel = doc.getSelection()
        if (sel && !sel.isCollapsed) return
        const x = (typeof event.clientX === 'number') ? event.clientX : null
        if (x === null || !isFinite(x)) {
            post('tap', {})
            return
        }
        const mapped = mapTapToHostViewport(doc, x)
        if (!mapped) {
            // No reliable host-viewport mapping — toggle chrome rather than
            // risk a wrong side-tap classification.
            post('tap', {})
            return
        }
        post('tap', { x: mapped.x, w: mapped.w })
    })
})

// Bug #108 REOPEN: convert a click's iframe-internal `clientX` into the host
// viewport's coordinate space + return the host viewport width, so
// `ReaderTapZoneRouter`'s 30/40/30 zone split lands on the screen the user
// actually sees. Returns `null` when no usable mapping exists (caller then
// posts the bare chrome-toggle tap).
//
// - `frameEl` is the iframe element hosting this section, read from the
//   section document's own window. Its `getBoundingClientRect().left` is the
//   horizontal shift foliate-js applies to page through columns (0 on the
//   first column, negative on later columns).
// - `hostWin` is the window that OWNS that iframe (the foliate host page).
//   Its `innerWidth` is the on-screen reader width — the correct `w`.
// - When `frameEl` is absent (top-level / non-iframe renderer), `clientX`
//   and `documentElement.clientWidth` are already host-relative, so we use
//   them directly.
//
// We do NOT fall back to the iframe element's own width when the host
// viewport width is unavailable: that width is the WIDE multi-column iframe
// (the very thing that broke `clientX`/`clientWidth` parity), so using it
// would re-introduce the mixed-coordinate bug. When `hostWin.innerWidth`
// isn't a usable number we return `null` so the caller posts the bare
// chrome-toggle `tap` (the safe default) rather than risk a wrong side-tap.
function mapTapToHostViewport(doc, clientX) {
    try {
        // `docWin` is the section document's own window — NOT the module-level
        // `view` (<foliate-view>). Named distinctly to avoid shadowing it.
        const docWin = doc.defaultView
        const frameEl = docWin && docWin.frameElement
        if (!frameEl) {
            // No nested iframe → clientX / clientWidth are already in the
            // host viewport space (matches the EPUB top-level-document case).
            const w = doc.documentElement?.clientWidth
                || (docWin && docWin.innerWidth) || 0
            if (!isFinite(w) || w <= 0) return null
            return { x: clientX, w: w }
        }
        const frameLeft = frameEl.getBoundingClientRect().left
        const hostWin = frameEl.ownerDocument
            && frameEl.ownerDocument.defaultView
        const hostW = hostWin && hostWin.innerWidth
        // Only the HOST viewport width is a valid `w`. No iframe-width
        // fallback — that would re-mix coordinate spaces (Bug #108).
        if (!isFinite(frameLeft) || !isFinite(hostW) || hostW <= 0) return null
        return { x: clientX + frameLeft, w: hostW }
    } catch (e) {
        // Cross-origin frame access (should not happen for blob: sections,
        // but defensive) — no reliable mapping.
        return null
    }
}

// Import Overlayer for draw-annotation handler
import { Overlayer } from './overlayer.js'

// --- Public API (Swift → JS) ---

let bookReady = false
let currentBook = null

window.readerAPI = {
    // Open a book from URL (fetched by Foliate-js)
    async open(url) {
        try {
            await view.open(url)
            bookReady = true
            currentBook = view.book

            // Send book metadata and TOC to Swift
            const meta = currentBook.metadata ?? {}
            const toc = currentBook.toc ?? []
            post('book-ready', {
                title: meta.title ?? '',
                author: typeof meta.author === 'string'
                    ? meta.author
                    : meta.author?.join?.(', ') ?? '',
                language: meta.language ?? '',
                toc: serializeTOC(toc),
                sections: currentBook.sections?.length ?? 0,
                layout: currentBook.rendition?.layout ?? 'reflowable',
            })
        } catch (e) {
            post('error', {
                message: e.message ?? String(e),
                type: e.constructor?.name ?? 'Error',
            })
        }
    },

    // Initialize with saved position
    init(opts) {
        if (!opts) return view.init({})
        if (opts.cfi) return view.init({ lastLocation: opts.cfi })
        if (opts.fraction != null) return view.goToFraction(opts.fraction)
        return view.init({})
    },

    // Navigation
    next() { view.next() },
    prev() { view.prev() },
    goLeft() { view.goLeft() },
    goRight() { view.goRight() },
    goTo(target) { view.goTo(target) },
    goToFraction(f) { view.goToFraction(f) },

    // Annotations
    addAnnotation(annotation) { view.addAnnotation(annotation) },
    deleteAnnotation(annotation) { view.deleteAnnotation(annotation) },
    showAnnotation(annotation) { view.showAnnotation(annotation) },

    // Selection
    deselect() { view.deselect() },

    // Search (async generator → posts results)
    async search(opts) {
        try {
            for await (const result of view.search(opts)) {
                if (result === 'done') {
                    post('search-done', {})
                    break
                }
                if (result.progress != null) {
                    post('search-progress', { progress: result.progress })
                } else {
                    post('search-result', result)
                }
            }
        } catch (e) {
            post('error', { message: `Search failed: ${e.message}` })
        }
    },
    clearSearch() { view.clearSearch() },

    // TTS
    async initTTS(granularity) {
        view.initTTS(granularity ?? 'word', range => {
            view.renderer.scrollToAnchor(range)
        })
    },
    tts: {
        start() {
            const ssml = view.tts?.start?.()
            if (ssml) post('tts-ssml', { ssml })
            return ssml
        },
        next() {
            const ssml = view.tts?.next?.()
            if (ssml) post('tts-ssml', { ssml })
            return ssml
        },
        prev() {
            const ssml = view.tts?.prev?.()
            if (ssml) post('tts-ssml', { ssml })
            return ssml
        },
        setMark(mark) { view.tts?.setMark?.(mark) },
    },

    // Theme / Layout
    setStyles(css) {
        view.renderer?.setStyles?.(css)
    },
    setLayout(opts) {
        const r = view.renderer
        if (!r) return
        if (opts.flow) r.setAttribute('flow', opts.flow)
        if (opts.margin != null) r.setAttribute('margin', String(opts.margin))
        if (opts.gap != null) r.setAttribute('gap', String(opts.gap))
        if (opts.maxInlineSize != null) r.setAttribute('max-inline-size', String(opts.maxInlineSize))
        if (opts.maxBlockSize != null) r.setAttribute('max-block-size', String(opts.maxBlockSize))
        if (opts.maxColumnCount != null) r.setAttribute('max-column-count', String(opts.maxColumnCount))
    },

    // Feature #57: whole-book plain-text extraction for TTS.
    // Walks `currentBook.sections` (the same pattern view.search()'s
    // `#searchBook` uses), builds an off-screen Document per section
    // via `createDocument()`, and concatenates the body text. Runs on
    // the host page where `currentBook` is in scope — no shadow-root
    // or iframe traversal. Returns a Promise<string> that
    // evaluateJavaScript is expected to resolve to a Swift String.
    // A section that fails to parse is skipped (partial text is
    // better than no TTS); a book with no sections returns ''.
    async extractPlainText() {
        if (!bookReady || !currentBook?.sections) return ''
        const parts = []
        for (const section of currentBook.sections) {
            if (typeof section.createDocument !== 'function') continue
            try {
                const doc = await section.createDocument()
                const text = (doc?.body?.textContent ?? '').trim()
                if (text) parts.push(text)
            } catch (e) {
                console.warn('[foliate-host] extractPlainText section failed:', e)
            }
        }
        return parts.join('\n\n')
    },

    // Cleanup
    close() {
        view.close()
        bookReady = false
        currentBook = null
    },

    // Debug
    getState() {
        return {
            bookReady,
            lastLocation: view.lastLocation,
            sections: currentBook?.sections?.length ?? 0,
        }
    },
}

// --- Utilities ---

function serializeTOC(toc) {
    if (!toc) return []
    return toc.map(item => ({
        label: item.label ?? '',
        href: item.href ?? '',
        subitems: item.subitems ? serializeTOC(item.subitems) : [],
    }))
}

// Signal to Swift that the bridge is loaded
post('bridge-ready', {})
