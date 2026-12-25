// Shpindle (task 0173): a reading position as a place in the chapter's text.
// Not part of upstream Readium; hand-written, not built by webpack.
//
// The anchor is a character offset of the first visible character, counted in
// the chapter's normalized text: text nodes in document order, whitespace runs
// collapsed to one space, each replaced element (img, svg, video, ...) one
// U+FFFC. About 32 characters either side verify (and repair) it.
//
// EPUBReflowableSpreadView injects it into each reflowable resource. It
// resolves a locator's anchor during the spread load, before the page is
// shown, and captures one for every location the navigator reports. Until the
// reader moves, the anchor is "sticky": a relayout (late fonts or settings,
// insets, rotation) puts its page back on screen. Every move (a turn, a drag, a
// jump) unsticks it first, and the next reported location sticks the new one.
//
// It also guards the page a turn, a jump or a relayout landed on (task 0253,
// "Landed page" below): WebKit can put an older scroll offset back.
//
// Everything is on `window.__vrAnchor`; it is plain DOM work.
(() => {
    if (window.__vrAnchor) return;

    const OBJECT = "￼";
    // Context either side, in UTF-16 units (as JS strings count); the Swift
    // side accepts at most MAX_CONTEXT, and so does `locate`.
    const CONTEXT = 32;
    const MAX_CONTEXT = 64;
    const REPLACED = new Set(["IMG", "SVG", "VIDEO", "AUDIO", "CANVAS", "IFRAME", "OBJECT", "EMBED", "MATH", "svg", "math"]);
    const SKIPPED = new Set(["SCRIPT", "STYLE", "HEAD", "TEMPLATE", "NOSCRIPT", "script", "style", "head", "template", "noscript"]);
    const WS = /[ \t\n\r\f]+/g;

    // Elements the reader adds to a chapter: Readium's virtual column and
    // decoration groups, the app's low-light filter host and styles.
    function isForeign(el) {
        const id = el.id || "";
        return id.startsWith("readium-") || id.startsWith("vr-") || id.startsWith("shpindle-")
            || (el.dataset && el.dataset.group !== undefined);
    }

    // ----- Index of the chapter's normalized text --------------------------

    let index = null;
    const stats = { builds: 0, buildMs: 0, captures: 0, caretHits: 0, searches: 0, lastCaptureMs: 0 };

    function build() {
        const t0 = performance.now();
        const entries = [];   // {node, start, len, lead, object}
        const parts = [];
        let length = 0;
        let prevSpace = false;
        const byNode = new Map();
        const root = document.body;
        if (!root) return null;
        const stack = [root];
        // Depth-first, document order, without descending into replaced elements.
        while (stack.length) {
            const node = stack.pop();
            if (node.nodeType === Node.TEXT_NODE || node.nodeType === Node.CDATA_SECTION_NODE) {
                const raw = node.data;
                let text = raw.replace(WS, " ");
                let lead = false;
                if (prevSpace && text.charCodeAt(0) === 32) { text = text.slice(1); lead = true; }
                if (text.length === 0) continue;
                const entry = { node, start: length, len: text.length, lead, object: false };
                byNode.set(node, entries.length);
                entries.push(entry);
                parts.push(text);
                length += text.length;
                prevSpace = text.charCodeAt(text.length - 1) === 32;
                continue;
            }
            if (node.nodeType !== Node.ELEMENT_NODE) continue;
            if (node !== root) {
                if (SKIPPED.has(node.tagName) || isForeign(node)) continue;
                if (REPLACED.has(node.tagName)) {
                    byNode.set(node, entries.length);
                    entries.push({ node, start: length, len: 1, lead: false, object: true });
                    parts.push(OBJECT);
                    length += 1;
                    prevSpace = false;
                    continue;
                }
            }
            const children = node.childNodes;
            for (let i = children.length - 1; i >= 0; i--) stack.push(children[i]);
        }
        stats.builds++;
        stats.buildMs += performance.now() - t0;
        return { entries, byNode, text: parts.join(""), length };
    }

    function ensureIndex() {
        if (!index) index = build();
        return index;
    }

    function isForeignNode(node) {
        for (let n = node; n && n !== document.body; n = n.parentNode) {
            if (n.nodeType === Node.ELEMENT_NODE && isForeign(n)) return true;
        }
        return false;
    }

    // Only content changes drop the index; Readium's own and the app's
    // elements come and go on every relayout and are not part of the text.
    new MutationObserver((mutations) => {
        if (!index) return;
        for (const m of mutations) {
            if (isForeignNode(m.target)) continue;
            if (m.type === "childList") {
                const nodes = [...m.addedNodes, ...m.removedNodes];
                if (nodes.length && nodes.every((n) => n.nodeType === Node.ELEMENT_NODE && isForeign(n))) continue;
            }
            index = null;
            return;
        }
    }).observe(document.documentElement, { childList: true, characterData: true, subtree: true });

    function entryIndexAt(offset) {
        const entries = index.entries;
        let lo = 0, hi = entries.length - 1;
        while (lo < hi) {
            const mid = (lo + hi + 1) >> 1;
            if (entries[mid].start <= offset) lo = mid; else hi = mid - 1;
        }
        return lo;
    }

    function entryAt(offset) { return index.entries[entryIndexAt(offset)]; }

    // Raw offset in `entry.node` of the normalized character `k` of that node.
    function toRaw(entry, k) {
        const raw = entry.node.data;
        let i = 0, n = 0;
        if (entry.lead) while (i < raw.length && isWS(raw.charCodeAt(i))) i++;
        while (i < raw.length) {
            if (n === k) return i;
            if (isWS(raw.charCodeAt(i))) { while (i < raw.length && isWS(raw.charCodeAt(i))) i++; }
            else i++;
            n++;
        }
        return raw.length;
    }

    // Normalized character in `entry.node` at raw offset `r`.
    function fromRaw(entry, r) {
        const raw = entry.node.data;
        let i = 0, n = 0;
        if (entry.lead) while (i < raw.length && isWS(raw.charCodeAt(i))) i++;
        while (i < raw.length && i < r) {
            if (isWS(raw.charCodeAt(i))) {
                while (i < raw.length && isWS(raw.charCodeAt(i))) i++;
                if (i > r) return n; // inside a run: the space itself
            } else i++;
            n++;
        }
        return Math.min(n, entry.len - 1);
    }

    function isWS(c) { return c === 32 || c === 9 || c === 10 || c === 13 || c === 12; }

    const scratch = document.createRange();

    // The rect of one normalized character, or null when it draws nothing.
    function rectOf(offset) {
        const entry = entryAt(offset);
        if (entry.object) {
            const r = entry.node.getBoundingClientRect();
            return (r.width || r.height) ? r : null;
        }
        const raw = toRaw(entry, offset - entry.start);
        if (raw >= entry.node.data.length) return null;
        scratch.setStart(entry.node, raw);
        scratch.setEnd(entry.node, raw + 1);
        const rects = scratch.getClientRects();
        for (const r of rects) if (r.width > 0 || r.height > 0) return r;
        return null;
    }

    // Whether an entry's node draws anything at all (a hidden section's text
    // draws nothing). Memoized for one capture/resolve/check: the layout does
    // not change inside one.
    let drawMemo = null;
    function entryDraws(i) {
        if (drawMemo && drawMemo.has(i)) return drawMemo.get(i);
        const entry = index.entries[i];
        let draws = false;
        if (entry.object) {
            const r = entry.node.getBoundingClientRect();
            draws = !!(r.width || r.height);
        } else {
            scratch.selectNodeContents(entry.node);
            for (const r of scratch.getClientRects()) if (r.width > 0 || r.height > 0) { draws = true; break; }
        }
        if (drawMemo) drawMemo.set(i, draws);
        return draws;
    }

    function measured(fn) {
        const outer = drawMemo === null;
        if (outer) drawMemo = new Map();
        try { return fn(); } finally { if (outer) drawMemo = null; }
    }

    // The first character at or after `offset` that draws, and its rect; whole
    // nodes that draw nothing are skipped in one step.
    function nextDrawing(offset) {
        if (offset >= index.length) return null;
        let i = entryIndexAt(offset);
        let o = offset;
        while (i < index.entries.length) {
            const entry = index.entries[i];
            const end = entry.start + entry.len;
            // One character first: the whole node is measured only when it
            // does not draw.
            const r = o < end ? rectOf(o) : null;
            if (r) return { offset: o, rect: r };
            if (o < end && entryDraws(i)) {
                for (o++; o < end; o++) {
                    const r = rectOf(o);
                    if (r) return { offset: o, rect: r };
                }
            }
            i++;
            if (i < index.entries.length) o = index.entries[i].start;
        }
        return null;
    }

    // The last character before `offset` that draws, and its rect.
    function previousDrawing(offset) {
        if (offset <= 0) return null;
        let i = entryIndexAt(offset - 1);
        let o = offset - 1;
        while (i >= 0) {
            const entry = index.entries[i];
            const r = o >= entry.start ? rectOf(o) : null;
            if (r) return { offset: o, rect: r };
            if (o >= entry.start && entryDraws(i)) {
                for (o--; o >= entry.start; o--) {
                    const r = rectOf(o);
                    if (r) return { offset: o, rect: r };
                }
            }
            i--;
            if (i >= 0) o = index.entries[i].start + index.entries[i].len - 1;
        }
        return null;
    }

    // ----- Pages in the live layout ------------------------------------------

    function isScroll() {
        return document.documentElement.style.getPropertyValue("--USER__view").trim() === "readium-scroll-on";
    }

    function isRTL() {
        const s = getComputedStyle(document.documentElement);
        return s.direction === "rtl" || s.writingMode === "vertical-rl";
    }

    function layout() {
        const root = document.scrollingElement || document.documentElement;
        const width = window.innerWidth;
        return {
            scroll: isScroll(), rtl: isRTL(), width, height: window.innerHeight,
            scrollWidth: root.scrollWidth, scrollHeight: root.scrollHeight,
            pageCount: Math.max(1, Math.round(root.scrollWidth / width)),
            page: Math.round(Math.abs(window.scrollX) / width),
        };
    }

    // The screen page a rect is on (paginated), or its document y (scroll).
    function pageOfRect(rect, L) {
        if (L.scroll) return rect.top + window.scrollY;
        const x = (rect.left + rect.right) / 2 + window.scrollX;
        return L.rtl ? Math.floor((L.width - x) / L.width) : Math.floor(x / L.width);
    }

    // The page of `offset`; a character that draws nothing takes the next
    // drawing one's (null when nothing after it draws).
    function pageOf(offset, L) {
        const d = nextDrawing(offset);
        return d ? pageOfRect(d.rect, L) : null;
    }

    // ----- Save ---------------------------------------------------------------

    // The first character on the visible page. A caret probe at the column's
    // top-left answers in one step; it is accepted only if the drawing
    // character before it is on an earlier page. Otherwise a binary search
    // finds the first offset whose next drawing character is on this page or
    // later (text that draws nothing, such as a hidden section, takes the page
    // of the text after it), in about log2(chapter length) steps.
    function firstVisibleOffset(L) {
        if (index.length === 0) return 0;
        const probe = caretProbe(L);
        if (probe !== null && pageOf(probe, L) === L.page && before(probe, L)) {
            stats.caretHits++;
            return probe;
        }
        stats.searches++;
        let lo = 0, hi = index.length - 1;
        while (lo < hi) {
            const mid = (lo + hi) >> 1;
            const p = pageOf(mid, L);
            if (p === null || p >= L.page) hi = mid; else lo = mid + 1;
        }
        const d = nextDrawing(lo);
        return d ? d.offset : lo;
    }

    // The drawing character before `offset` is on an earlier page.
    function before(offset, L) {
        const d = previousDrawing(offset);
        return !d || pageOfRect(d.rect, L) < L.page;
    }

    function caretProbe(L) {
        if (L.scroll || !document.caretRangeFromPoint) return null;
        const body = getComputedStyle(document.body);
        const html = getComputedStyle(document.documentElement);
        const padLeft = (parseFloat(html.paddingLeft) || 0) + (parseFloat(body.paddingLeft) || 0);
        const padRight = (parseFloat(html.paddingRight) || 0) + (parseFloat(body.paddingRight) || 0);
        const padTop = (parseFloat(html.paddingTop) || 0) + (parseFloat(body.paddingTop) || 0);
        const x = L.rtl ? L.width - padRight - 2 : padLeft + 2;
        const y = padTop + 4;
        const range = document.caretRangeFromPoint(x, y);
        if (!range) return null;
        const node = range.startContainer;
        const i = index.byNode.get(node);
        if (i === undefined) return null;
        const entry = index.entries[i];
        if (entry.object) return entry.start;
        return entry.start + fromRaw(entry, range.startOffset);
    }

    function isHigh(c) { return c >= 0xD800 && c <= 0xDBFF; }
    function isLow(c) { return c >= 0xDC00 && c <= 0xDFFF; }

    function capture() { return measured(captureNow); }

    function captureNow() {
        const t0 = performance.now();
        if (!ensureIndex()) return null;
        const L = layout();
        const text = index.text;
        let offset;
        if (L.scroll) {
            // Scroll mode: the first drawing character at or below the top edge.
            let lo = 0, hi = Math.max(0, index.length - 1);
            while (lo < hi) {
                const mid = (lo + hi) >> 1;
                const d = nextDrawing(mid);
                if (!d || d.rect.bottom > 0) hi = mid; else lo = mid + 1;
            }
            const d = nextDrawing(lo);
            offset = d ? d.offset : lo;
        } else {
            offset = firstVisibleOffset(L);
        }
        // Never between the halves of a surrogate pair, at the anchor or at
        // either end of its context (a lone half does not survive the trip
        // through Swift strings).
        if (offset > 0 && isLow(text.charCodeAt(offset)) && isHigh(text.charCodeAt(offset - 1))) offset--;
        let from = Math.max(0, offset - CONTEXT);
        if (from > 0 && isLow(text.charCodeAt(from))) from++;
        let to = Math.min(text.length, offset + CONTEXT);
        if (to < text.length && isHigh(text.charCodeAt(to - 1))) to--;
        stats.captures++;
        stats.lastCaptureMs = performance.now() - t0;
        return { v: 1, offset, length: index.length, prefix: text.slice(from, offset), suffix: text.slice(offset, to) };
    }

    // ----- Restore -------------------------------------------------------------

    // The offset the anchor points at in this chapter's text, repaired from its
    // context when the text no longer matches at the saved offset.
    // The work is bounded: contexts are cut to MAX_CONTEXT units, and each
    // repair is one search forward and one backward from the saved offset
    // (native string searches), however often the context repeats.
    function locate(anchor) {
        const text = index.text;
        const offset = Math.max(0, Math.min(anchor.offset | 0, Math.max(0, index.length - 1)));
        const prefix = String(anchor.prefix || "").slice(-MAX_CONTEXT);
        const suffix = String(anchor.suffix || "").slice(0, MAX_CONTEXT);
        if (text.slice(offset - prefix.length, offset) === prefix && text.startsWith(suffix, offset)) {
            return { offset, mode: "exact" };
        }
        // The occurrence of `needle` that puts the anchor (`shift` into it)
        // nearest the saved offset.
        const nearest = (needle, shift) => {
            if (needle.length < 8) return null;
            const origin = Math.max(0, offset - shift);
            const after = text.indexOf(needle, origin);
            const before = origin > 0 ? text.lastIndexOf(needle, origin - 1) : -1;
            if (after === -1 && before === -1) return null;
            if (after === -1) return before + shift;
            if (before === -1) return after + shift;
            return (after - origin <= origin - before ? after : before) + shift;
        };
        let found = nearest(prefix + suffix, prefix.length);
        if (found !== null) return { offset: found, mode: "context" };
        found = nearest(suffix, 0);
        if (found !== null) return { offset: found, mode: "suffix" };
        found = nearest(prefix, prefix.length);
        if (found !== null) return { offset: Math.min(found, index.length - 1), mode: "prefix" };
        return { offset, mode: "offset" };
    }

    // Where the anchor is in the live layout.
    function resolve(anchor) { return measured(() => resolveNow(anchor)); }

    function resolveNow(anchor) {
        const t0 = performance.now();
        if (!ensureIndex() || !anchor) return null;
        const L = layout();
        const at = locate(anchor);
        const page = pageOf(at.offset, L);
        if (page === null) return null;
        const progression = L.scroll ? page / Math.max(1, L.scrollHeight) : page / L.pageCount;
        return { offset: at.offset, mode: at.mode, page, pageCount: L.pageCount, progression,
                 ms: performance.now() - t0 };
    }

    // Resolves after web fonts and two frames without a layout change, or
    // after `maxMs` at most: a web view that is not drawing (off screen, app in
    // the background) gets no animation frames.
    async function settle(maxMs = 1000) {
        const deadline = performance.now() + maxMs;
        const timeout = (ms) => new Promise((done) => setTimeout(done, Math.max(0, ms)));
        if (document.fonts && document.fonts.ready) await Promise.race([document.fonts.ready, timeout(maxMs)]);
        let last = "", same = 0;
        while (same < 2 && performance.now() < deadline) {
            // Each wait ends by the deadline, so the whole settle does.
            const left = deadline - performance.now();
            await Promise.race([new Promise((done) => requestAnimationFrame(() => done())), timeout(Math.min(50, left))]);
            const L = layout();
            const key = L.width + ":" + L.height + ":" + L.scrollWidth + ":" + L.scrollHeight;
            same = key === last ? same + 1 : 0;
            last = key;
        }
    }

    function scrollToPage(page, L) {
        if (L.scroll) { window.scrollTo({ top: page, behavior: "instant" }); return; }
        const x = page * L.width * (L.rtl ? -1 : 1);
        window.scrollTo({ left: x, behavior: "instant" });
    }

    // ----- Sticky anchor -------------------------------------------------------

    // Until the reader moves, a relayout puts the anchor's page back on screen.
    let sticky = null;
    let pendingFrame = 0;
    const relayouts = { count: 0, moved: 0 };

    // The layout and page the sticky anchor was last held on.
    let held = { key: "", width: 0, page: -1 };
    function layoutKey(L) { return L.width + ":" + L.height + ":" + L.scrollWidth + ":" + L.scrollHeight; }
    function hold() {
        const L = layout();
        held = { key: layoutKey(L), width: L.width, page: L.page };
    }

    // Scrolls to the anchor's page if another one is on screen.
    function place(anchor) {
        const r = resolve(anchor);
        if (!r) return null;
        const L = layout();
        const before = held;
        const sameLayout = layoutKey(L) === before.key;
        const samePage = r.page === before.page;
        // What put the page there: a landing still guarded, else unknown
        // ("turn"); content moving inside the layout is a reflow.
        const src = !samePage ? "reflow" : isGuarded() ? landed.src : "turn";
        r.moved = r.page !== L.page;
        if (r.moved) {
            relayouts.moved++;
            scrollToPage(r.page, L);
            // Same layout, same anchor page, another page on screen: not a
            // relayout's doing, an older offset was put back.
            if (sameLayout && samePage) reportRepair(L.page, r.page, src);
        }
        hold();
        // The anchor has the last word: also when content moved inside the same
        // layout (an image arriving), the page it is on now is the landed one.
        if (!sameLayout) land(L.width !== before.width && before.key ? "rotate" : "reflow");
        else if (r.moved) land(src);
        return r;
    }

    // Places the sticky anchor again. A revert of the landed page is repaired
    // first, on that budget: once it is spent, `repair` lets go of the anchor
    // too, or placing it would start the fight over. Null without an anchor.
    function placeSticky() {
        repair();
        return sticky && place(sticky);
    }

    // ----- Landed page (task 0253) ---------------------------------------------

    // WebKit's UI and web processes each keep the scroll offset. After a move
    // made by script, an older offset still on its way from the UI process can
    // be applied over it: the page jumps back, and since the page is where it
    // was before the move, nothing is reported. So the page a turn, jump or
    // relayout landed on is kept for a moment, and a scroll away from it with
    // nobody asking is undone. Every deliberate move (`unstick`: a drag, a
    // turn, a jump) forgets it first, a selection is left alone, another layout
    // is the relayout code's, and after MAX_REPAIRS the page stays put: the
    // sticky anchor is dropped with it, and the next report sticks a new one.
    const LANDED_MS = 1000;
    const MAX_REPAIRS = 2;
    let landed = null; // { page, key, src, until, repairs }

    // Keeps the page now on screen. `src`: turn, rotate or reflow.
    function land(src) {
        const L = layout();
        if (L.scroll || !(L.width > 0)) { landed = null; return; }
        const key = layoutKey(L);
        const again = landed && landed.key === key && landed.page === L.page;
        landed = { page: L.page, key, src, until: performance.now() + LANDED_MS, repairs: again ? landed.repairs : 0 };
    }

    function isGuarded() { return !!landed && performance.now() <= landed.until; }

    // Whether the page on screen is an older one put back over the landed one.
    function isReverted(L) {
        if (!isGuarded() || L.scroll) return false;
        if (layoutKey(L) !== landed.key || L.page === landed.page) return false;
        const selection = document.getSelection();
        return !selection || selection.isCollapsed;
    }

    function reportRepair(from, to, src) {
        const handler = window.webkit && window.webkit.messageHandlers
            && window.webkit.messageHandlers.turnRevertRepaired;
        if (handler) handler.postMessage({ from, to, src });
    }

    function repair() {
        const L = layout();
        if (!isReverted(L)) return false;
        if (landed.repairs >= MAX_REPAIRS) { landed = null; sticky = null; return false; }
        landed.repairs++;
        scrollToPage(landed.page, L);
        reportRepair(L.page, landed.page, landed.src);
        return true;
    }

    window.addEventListener("scroll", repair, { passive: true });

    // An instant turn by one screen, `dx` > 0 to the right, counted from the
    // landed page when an older one was put back over it. False at the
    // chapter's edge (nothing moves), null when there is no layout to turn in.
    function turn(dx) {
        const L = layout();
        if (L.scroll || !(L.width > 0)) return null;
        const wasReverted = isReverted(L);
        const from = wasReverted ? landed.page : L.page;
        const to = from + ((dx > 0) === L.rtl ? -1 : 1);
        if (to < 0 || to >= L.pageCount) return false;
        if (wasReverted) reportRepair(L.page, from, landed.src);
        sticky = null;
        scrollToPage(to, L);
        land("turn");
        return true;
    }

    // A move made by WebKit itself, such as autoscroll while a selection
    // handle is dragged to the page edge, comes with no turn or drag to
    // unstick the anchor: a page change while text is selected, in the
    // layout the anchor was held in, is the reader moving. The landed page is
    // forgotten too, or it would come back when the selection is cleared.
    window.addEventListener("scroll", () => {
        if (!sticky && !landed) return;
        const selection = document.getSelection();
        if (!selection || selection.isCollapsed) return;
        const L = layout();
        const key = layoutKey(L);
        if (sticky && key === held.key && L.page !== held.page) sticky = null;
        if (landed && key === landed.key && L.page !== landed.page) landed = null;
    }, { passive: true });

    // The page on screen, and the one `progression` is in this layout (the
    // same page when there is nothing to compare).
    function pages(progression) {
        const L = layout();
        const page = Number.isFinite(L.page) ? L.page : 0;
        if (typeof progression !== "number" || L.scroll || !(L.width > 0)) return { page, expectedPage: page };
        return { page, expectedPage: Math.round(progression * L.scrollWidth / L.width) };
    }

    // Tells the navigator where the anchor is now (its DEBUG invariant).
    function report(reason, anchor) {
        const handler = window.webkit && window.webkit.messageHandlers
            && window.webkit.messageHandlers.anchorChecked;
        if (!handler || !anchor) return;
        const c = check(anchor);
        if (c) handler.postMessage(Object.assign({ reason }, c));
    }

    // Re-places at once, inside the observer callback: a style change's
    // mutation callback runs before the next layout and paint, a resize
    // observer's after layout and before paint, so no frame shows the old
    // column of the new layout. Two frames later (after Readium's own snap,
    // which runs on an animation frame) it checks again and reports.
    function onRelayout() {
        if (!sticky) return;
        relayouts.count++;
        placeSticky();
        if (pendingFrame) return;
        pendingFrame = requestAnimationFrame(() => {
            pendingFrame = requestAnimationFrame(() => {
                pendingFrame = 0;
                if (!sticky) return;
                placeSticky();
                report("relayout", sticky);
            });
        });
    }

    function observeLayout() {
        const ro = new ResizeObserver(onRelayout);
        ro.observe(document.documentElement);
        if (document.body) ro.observe(document.body);
        window.addEventListener("resize", onRelayout);
        if (document.fonts) document.fonts.addEventListener("loadingdone", onRelayout);
        new MutationObserver(onRelayout).observe(document.documentElement, { attributes: true, attributeFilter: ["style"] });
    }
    if (document.body) observeLayout(); else document.addEventListener("DOMContentLoaded", observeLayout);

    // ----- Debug invariant -----------------------------------------------------

    // Whether the anchor's character is on the page now on screen.
    function check(anchor) { return measured(() => checkNow(anchor)); }

    function checkNow(anchor) {
        if (!ensureIndex() || !anchor) return null;
        const L = layout();
        const at = locate(anchor);
        const page = pageOf(at.offset, L);
        const first = L.scroll ? null : firstVisibleOffset(L);
        return { visible: page === L.page, page, current: L.page, pageCount: L.pageCount,
                 offset: at.offset, firstVisible: first, mode: at.mode };
    }

    window.__vrAnchor = {
        capture, resolve, check, settle,
        // Restore in one call: settle, resolve, scroll, stick.
        async restore(anchor) {
            const t0 = performance.now();
            await settle();
            const r = place(anchor);
            sticky = anchor;
            report("restore", anchor);
            return r && Object.assign(r, { totalMs: performance.now() - t0 });
        },
        // The anchor of the page on screen, for a reported location: the
        // sticky one (put back on screen if a relayout is still pending), else
        // the first visible character, which then sticks. `moved`: the page
        // had to be put back, so a progression read before this call is stale.
        //
        // `progression` (optional): the one the anchor is to be reported with.
        // The scroll can jump back to an older page for a moment after a burst
        // of turns, so a new anchor sticks only when it was read on that
        // progression's page. The caller compares `page` with `expectedPage`.
        // `held`: the anchor was already sticky, so its page was checked then.
        current(progression) {
            // Never the anchor of a page put back over the landed one. After
            // a repair, a progression of another page is the reverted one's.
            const repaired = repair();
            if (sticky) {
                const r = place(sticky);
                const p = pages(progression);
                const moved = !!(r && r.moved) || (repaired && p.page !== p.expectedPage);
                return Object.assign({ anchor: sticky, moved, held: true }, p);
            }
            const a = capture();
            if (!a) return null;
            const p = pages(progression);
            const moved = repaired && p.page !== p.expectedPage;
            if (p.page === p.expectedPage) { sticky = a; hold(); }
            return Object.assign({ anchor: a, moved, held: false }, p);
        },
        // After layout has settled: the sticky anchor placed and checked.
        async settled() {
            await settle();
            placeSticky();
            return sticky ? check(sticky) : null;
        },
        stick(anchor) { sticky = anchor; hold(); },
        unstick() { sticky = null; landed = null; },
        turn,
        // A jump's instant scroll has just landed.
        landed() { land("turn"); },
        get sticky() { return sticky; },
        stats() { return Object.assign({}, stats, { relayouts: relayouts.count, relayoutMoves: relayouts.moved }); },
        // Test seams: forget the index, as a fresh chapter load would; the text.
        reset() { index = null; },
        text() { return ensureIndex() ? index.text : null; },
    };
})();
