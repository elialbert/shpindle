// Purpose: Feature #42 Phase 1 WI-9a — the pure, nonisolated Shpindle-`Locator`
// → Readium-`Locator` mapping that drives search / TOC / bookmark JUMP
// navigation in the Readium EPUB host. The page-turn intents (`.readerNextPage`
// / `.readerPreviousPage`) need no mapping — they call the navigator's
// `goForward` / `goBackward` directly — so only the locator jump translation
// lives here. `legacyRestoreTarget` (task 0012) is the stricter mapping used on
// open for positions saved without a Readium envelope.
//
// Key decisions:
// - Href resolution REUSES `ReadiumDecorationHighlightAdapter.resolveHref(_:against:)`
//   (exact → unique-suffix → unique-basename) — the SAME migration concern WI-8
//   solves for highlight decorations: a Shpindle `Locator` carries the LEGACY
//   engine's OPF-relative href (e.g. `chapter1.xhtml`), which must resolve to
//   Readium's container-relative reading-order href (e.g. `OEBPS/chapter1.xhtml`)
//   or the navigator can't route the jump. No duplicate resolution logic.
// - Fallback (mirrors the adapter's decoration path): when no safe spine match
//   is found — or no spine list is supplied — keep the RAW stored href so an
//   EPUB whose href already matches Readium's form still navigates, rather than
//   silently dropping the jump.
// - text-quote carry-through: a search result's `textQuote` + before/after
//   context map onto `Locator.Text(after:before:highlight:)` so Readium can
//   emphasise the matched phrase on arrival (the navigator anchors by the quote;
//   `progression` lands the scroll). nil quote → default empty `Text`.
// - nil/empty href → nil (unrenderable jump; the caller no-ops). nil progression
//   → nil `progression` in `Locations` (Readium lands at the resource start).
// - Pure + `nonisolated static` so the mapping unit-tests without a render.
//
// @coordinates-with ReadiumEPUBReaderViewModel.swift, ReadiumEPUBHost.swift,
//   ReadiumDecorationHighlightAdapter.swift, Locator.swift

#if canImport(UIKit)
import Foundation
import ReadiumShared

extension ReadiumEPUBReaderViewModel {

    /// Maps a Shpindle `Locator` (from a TOC / bookmark / search-result tap) to a
    /// Readium `Locator` the navigator can `go(to:)`. Resolves the locator's
    /// (legacy, OPF-relative) href against the publication's container-relative
    /// reading-order `spineHrefs` via the shared
    /// `ReadiumDecorationHighlightAdapter.resolveHref` (no safe match falls back
    /// to the raw href). Returns nil for a missing/empty href.
    nonisolated static func readiumLocator(
        fromShpindle shpindleLocator: Locator,
        spineHrefs: [String]
    ) -> ReadiumShared.Locator? {
        guard let storedHref = shpindleLocator.epubResourceHref, !storedHref.isEmpty else {
            return nil
        }
        let resolved = ReadiumDecorationHighlightAdapter
            .resolveHref(storedHref, against: spineHrefs) ?? storedHref
        guard let relative = RelativeURL(path: resolved) else {
            return nil
        }
        let text = ReadiumShared.Locator.Text(
            after: shpindleLocator.textContextAfter,
            before: shpindleLocator.textContextBefore,
            highlight: shpindleLocator.textQuote
        )
        return ReadiumShared.Locator(
            href: relative,
            mediaType: .xhtml,
            locations: ReadiumShared.Locator.Locations(
                fragments: shpindleLocator.epubFragment.map { [$0] } ?? [],
                progression: shpindleLocator.progression
            ),
            text: text
        )
    }

    /// Where to open a book whose saved position has no Readium envelope (task
    /// 0012: rows and sync / backup payloads written by the removed WKWebView
    /// engine). In order: the saved chapter; else the chapter start nearest the
    /// saved book progress; else nil (open at the start). Never returns a
    /// resource that is not in `spineHrefs`. CFIs are ignored — Readium cannot
    /// anchor them.
    nonisolated static func legacyRestoreTarget(
        for saved: Locator,
        spineHrefs: [String]
    ) -> ReadiumShared.Locator? {
        if let index = legacySpineIndex(of: saved.epubResourceHref, in: spineHrefs) {
            return restoreLocator(
                spineHref: spineHrefs[index],
                fragments: saved.epubFragment.map { [$0] } ?? [],
                progression: unitInterval(saved.progression))
        }
        guard let total = unitInterval(saved.totalProgression), !spineHrefs.isEmpty else {
            return nil
        }
        let index = min(Int(total * Double(spineHrefs.count)), spineHrefs.count - 1)
        return restoreLocator(spineHref: spineHrefs[index], fragments: [], progression: nil)
    }

    /// The removed engine stored percent-DECODED, OPF-relative hrefs; Readium's
    /// reading order is URL-encoded and container-relative.
    private nonisolated static func legacySpineIndex(
        of stored: String?, in spineHrefs: [String]
    ) -> Int? {
        guard let stored, !stored.isEmpty else { return nil }
        if let exact = spineHrefs.firstIndex(of: stored) { return exact }
        let decoded = spineHrefs.map { $0.removingPercentEncoding ?? $0 }
        guard let match = ReadiumDecorationHighlightAdapter.resolveHref(
            stored.removingPercentEncoding ?? stored, against: decoded
        ) else { return nil }
        return decoded.firstIndex(of: match)
    }

    private nonisolated static func restoreLocator(
        spineHref: String, fragments: [String], progression: Double?
    ) -> ReadiumShared.Locator? {
        // `string:`, not `path:` — the reading-order href is already encoded.
        guard let url = AnyURL(string: spineHref) else { return nil }
        return ReadiumShared.Locator(
            href: url,
            mediaType: .xhtml,
            locations: ReadiumShared.Locator.Locations(
                fragments: fragments, progression: progression))
    }

    /// Stored numbers are untrusted: clamp to 0...1, drop NaN / infinity.
    private nonisolated static func unitInterval(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return min(max(value, 0), 1)
    }
}
#endif
