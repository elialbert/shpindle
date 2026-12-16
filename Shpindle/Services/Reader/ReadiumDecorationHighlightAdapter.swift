// Purpose: Feature #42 Phase 1 WI-8 — `HighlightRenderer` adapter for the
// Readium EPUB engine. Translates Shpindle's stored `HighlightRecord`s into
// Readium `Decoration`s and submits them to the live `EPUBNavigatorViewController`
// (a `DecorableNavigator`) via `apply(decorations:in:"highlights")`. Counterpart
// of the legacy `EPUBHighlightRenderer` (which emits CSS-Highlight-API JS).
//
// Key decisions:
// - Readium's `apply(decorations:in:)` is DECLARATIVE — it REPLACES the whole
//   group each call. So the adapter holds the active highlight set in memory
//   (`[UUID: HighlightRecord]`) and recomputes the full `[Decoration]` array on
//   every apply / remove / restore, re-submitting the entire `"highlights"`
//   group. There are no deltas to compute.
// - Re-anchoring is TEXT-QUOTE based, not XPath (WI-8a migration spike): each
//   `HighlightRecord` carries `selectedText` + the locator's text context, which
//   map onto `Locator.Text(before:after:highlight:)`. Readium re-anchors by the
//   quote, so the legacy `serializedRange` XPath is never consulted here and is
//   never mutated (flag-OFF returns to legacy XPath rendering losslessly).
// - Spine href source: prefer the EPUB anchor's href, else the locator's href.
//   A record without a non-empty selected-text quote, OR without a spine href,
//   is unrenderable (Readium anchors by the text quote, not href/progression) → SKIP
//   (never crash, never mutate the stored anchor).
// - The pure mapping (`decoration(for:)` + `tintColor(for:)`) is `nonisolated
//   static` so it unit-tests without a navigator.
// - `restore`'s `using evaluator` parameter is the legacy JS-routing seam; the
//   Readium path injects no JS, so it's accepted for protocol conformance and
//   ignored. `forHref` is likewise ignored: Readium decorations are book-wide
//   (the navigator renders only the decorations whose locators fall on visible
//   spine items), so chapter filtering is unnecessary — the full set is always
//   submitted and Readium decides what to draw.
//
// @coordinates-with HighlightRenderer.swift, ReadiumEPUBHost.swift,
//   NamedHighlightColor.swift, HighlightRecord.swift, AnnotationAnchor.swift

#if canImport(UIKit)
import Foundation
import UIKit
import ReadiumShared
import ReadiumNavigator

/// Renders Shpindle highlights in the Readium EPUB navigator via Readium
/// Decorations. Conforms to the shared `HighlightRenderer` lifecycle
/// (apply / remove / restore), the Readium counterpart of `EPUBHighlightRenderer`.
@MainActor
final class ReadiumDecorationHighlightAdapter: HighlightRenderer {

    /// The decoration group all Shpindle highlights live in. Readium replaces the
    /// whole group on each `apply(decorations:in:)`.
    static let group: DecorationGroup = "highlights"

    /// The navigator the decorations are submitted to. `DecorableNavigator` is
    /// not class-bound (`weak` is impossible), so the reference is strong but
    /// scoped: `detach()` nils it on host teardown (called from the
    /// representable's `dismantleUIViewController`), and the navigator itself is
    /// owned by the representable's controller lifecycle — so the adapter never
    /// outlives a torn-down navigator and there is no retain cycle past teardown.
    var navigator: (any DecorableNavigator)?
    /// Called after decorations on the page were replaced (the open picture is stale then).
    var onDecorationsChanged: (() -> Void)?

    /// The active highlight set, keyed by id. The full `"highlights"` group is
    /// recomputed from this on every mutation because Readium's apply replaces
    /// the whole group declaratively.
    private var records: [UUID: HighlightRecord] = [:]
    private var decoratedHrefs: Set<String> = []

    /// The publication's reading-order hrefs (full container-relative form, e.g.
    /// `OEBPS/chapter1.xhtml`). Set on `attach` from `publication.readingOrder`.
    /// A stored highlight's anchor href is the LEGACY engine's spine href (e.g.
    /// `chapter1.xhtml`, relative to the OPF), which does NOT match Readium's
    /// container-relative spine href — so each stored href is resolved against
    /// this list before a decoration's locator is built, else Readium can't
    /// route the decoration to a resource and it silently doesn't render
    /// (the migration href-mismatch — Risk 1 / the highlight-parity gate).
    var spineHrefs: [String] = []
    /// Task 0099: teammates' read-only annotations, painted in their own group.
    var teammateItems: [TeammateAnnotationDisplay] = []
    var teammateApplied = false
    /// The teammate decorations last submitted; an unchanged set is not resubmitted.
    var teammateSubmitted: [Decoration] = []
    /// Task 0227: you, for the badge your replies add at a teammate's highlight.
    var teammateMe: TeamMember?

    init() {}

    /// Binds the adapter to the live navigator + the publication's spine hrefs
    /// and submits the current set. Called from the host's representable once
    /// the navigator is built (the publication is in scope there).
    func attach(navigator: any DecorableNavigator, spineHrefs: [String]) {
        self.navigator = navigator
        self.spineHrefs = spineHrefs
        // A new navigator has no decorations to clear. Readium can queue a
        // clear on a loading spread and run it after that spread draws its set.
        // Teammates first so the user's own highlights paint on top of them.
        applyTeammateDecorations()
        observeTeammateInteractions(on: navigator)
        rebuildAndApply(clearingEmptyGroup: false)
        // Bug #302: make the highlights group tappable. Readium's
        // `observeDecorationInteractions` calls `setActivable()` on the group
        // (for current + future spreads), so a tap on a stored highlight
        // activates its decoration. The id on each `Decoration` is the
        // `HighlightRecord` UUID string, so the callback maps straight back to
        // the record and posts the cross-format `.readerHighlightTapped` — the
        // SAME event the legacy EPUB / Foliate / TXT paths post, which the host's
        // `unifiedHighlightPopoverPresenter` observes to open the edit popover.
        navigator.observeDecorationInteractions(inGroup: Self.group) { [weak self] event in
            guard let tapEvent = Self.tapEvent(
                forDecorationId: event.decoration.id, rect: event.rect, point: event.point
            ) else { return }
            // Task 0014: belt-and-suspenders suppression while the async
            // highlight lookup runs, so any concurrent `didTapAt` cannot turn
            // the page or toggle chrome before the card mounts.
            ReaderTapZoneRouter.armDismissGrace()
            // Task 0164/0166: a spot covered by several annotations lists them all;
            // what is under the tap is asked of the page itself.
            self?.presentTap(
                tapped: .own(tapEvent.highlightID), decorationId: event.decoration.id,
                point: event.point, rect: tapEvent.sourceRect
            ) {
                NotificationCenter.default.post(name: .readerHighlightTapped, object: tapEvent)
            }
        }
    }

    /// Pure mapping (unit-testable without a navigator): a decoration-activation
    /// id + optional rect / tap point → the cross-format `ReaderHighlightTapEvent`.
    /// Returns `nil` when the id is not a valid `HighlightRecord` UUID (a foreign
    /// decoration / malformed id), so a stray activation is ignored rather than
    /// posting a bogus tap.
    ///
    /// Bug #316: Readium's `OnDecorationActivatedEvent.rect` is nil for these
    /// decorations, so the popover degraded to the barren full-width bottom sheet
    /// (`sourceRect == .zero` → `.sheet`). When `rect` is absent, fall back to the
    /// event's tap `point` as a 1×1 anchor so the popover opens as the designed
    /// anchored CARD near the tapped word. Only a genuinely point-less activation
    /// (neither rect nor point — e.g. the format-agnostic Edit-handoff path) still
    /// degrades to `.zero`/sheet.
    nonisolated static func tapEvent(
        forDecorationId id: Decoration.Id,
        rect: CGRect?,
        point: CGPoint? = nil
    ) -> ReaderHighlightTapEvent? {
        guard let highlightID = UUID(uuidString: id) else { return nil }
        let anchor = rect
            ?? point.map { CGRect(origin: $0, size: CGSize(width: 1, height: 1)) }
            ?? .zero
        return ReaderHighlightTapEvent(highlightID: highlightID, sourceRect: anchor)
    }

    /// Drops the navigator reference on host teardown so no stale apply fires
    /// after the host leaves the hierarchy.
    func detach() {
        navigator = nil
        onDecorationsChanged = nil
        teammateApplied = false
        teammateSubmitted = []
        decoratedHrefs.removeAll()
    }

    func hasDecorations(in href: String) -> Bool {
        decoratedHrefs.contains(InkAnchorBuilder.normalizeHref(href))
    }

    /// Bug #316: the navigator's `UIView` — the host view a tapped highlight's
    /// popover anchors in. The concrete navigator is an
    /// `EPUBNavigatorViewController` (a `UIViewController`); Readium's
    /// `OnDecorationActivatedEvent.rect`/`point` are in THIS view's coordinate
    /// space, so anchoring the card here (rather than supplying no host → the
    /// `resolvedForm` sheet fallback) places it over the tapped word with no
    /// coordinate conversion. `nil` before `attach` / after `detach`.
    var hostView: UIView? { (navigator as? UIViewController)?.view }

    // MARK: - HighlightRenderer

    func apply(record: HighlightRecord) {
        records[record.highlightId] = record
        rebuildAndApply()
    }

    func remove(id: UUID) {
        records[id] = nil
        rebuildAndApply()
    }

    func restore(
        records newRecords: [HighlightRecord],
        forHref href: String?,
        using evaluator: ((String) -> Void)?
    ) {
        // `forHref` + `evaluator` are the legacy JS-routing seams; the Readium
        // path injects no JS and decorations are book-wide, so both are ignored
        // (see file header). The full set always replaces the group.
        records = Dictionary(
            newRecords.map { ($0.highlightId, $0) },
            uniquingKeysWith: { _, last in last }
        )
        rebuildAndApply()
    }

    // MARK: - Rebuild

    /// Recomputes the full decoration array from the active set and submits it,
    /// replacing the entire `"highlights"` group. No-op when no navigator is
    /// attached (the set is still tracked, applied on the next `attach`).
    private func rebuildAndApply(clearingEmptyGroup: Bool = true) {
        guard let navigator else { return }
        let hrefs = spineHrefs
        // Task 0227: a reply whose root is drawn folds into it (one highlight, stacked badges).
        let hidden = threadPlan.hiddenOwn
        let decorations = records.values.filter { !hidden.contains($0.highlightId) }
            .compactMap { Self.decoration(for: $0, spineHrefs: hrefs) }
        decoratedHrefs = Set(decorations.map { InkAnchorBuilder.normalizeHref($0.locator.href.string) })
        guard clearingEmptyGroup || !decorations.isEmpty else { return }
        navigator.apply(decorations: decorations, in: Self.group)
        onDecorationsChanged?()
        // Which teammate annotations are tappable depends on the own set.
        applyTeammateDecorations()
    }

    /// Resolved href and quote of each own highlight, for teammate overlap checks.
    var ownSpans: [(href: String, quote: String)] {
        let hidden = threadPlan.hiddenOwn
        return records.values.compactMap { record in
            guard !hidden.contains(record.highlightId) else { return nil }
            guard let stored = Self.spineHref(for: record) else { return nil }
            return (Self.resolveHref(stored, against: spineHrefs) ?? stored, record.selectedText)
        }
    }

    /// Task 0164: every annotation (yours and teammates') at the tapped spot, for
    /// the overlap popover. `hit` is what the page found under the tap (task 0166);
    /// nil falls back to quote overlap. True when it posted the popover event.
    func postOverlapIfAny(tapped: AnnotationRef, hit: [AnnotationRef]? = nil, rect: CGRect) -> Bool {
        func href(_ stored: String?) -> String? {
            stored.map { Self.resolveHref($0, against: spineHrefs) ?? $0 }
        }
        // Task 0227: folded replies are not drawn, so they are not "at the spot" either.
        let plan = threadPlan
        let own = records.values.filter { !plan.hiddenOwn.contains($0.highlightId) }
        let candidates =
            own.map { AnnotationOverlap.candidate(own: $0, location: href(Self.spineHref(for: $0))) }
            + teammateItems.filter { !plan.hiddenTeammates.contains($0.id) }.map {
                AnnotationOverlap.candidate(teammate: $0, location: href($0.annotation.href))
            }
        return AnnotationOverlap.postIfOverlapping(
            tapped: tapped, hit: hit, candidates: candidates, own: own, teammates: teammateItems, rect: rect)
    }

    /// Task 0227: your highlights, for the thread plan.
    var ownRecords: [HighlightRecord] { Array(records.values) }

    /// Task 0227: which replies fold into their root, and the badges they add.
    var threadPlan: AnnotationThreadRenderPlan {
        AnnotationThreads.renderPlan(own: ownRecords, teammates: teammateItems, me: teammateMe)
    }

    // MARK: - Pure mapping (unit-testable without a navigator)

    /// Maps a `HighlightRecord` to a Readium `Decoration`, or `nil` when the
    /// record is unrenderable.
    ///
    /// Gate-4 round-1 Low: Readium re-anchors a decoration from the locator's
    /// `text.highlight` quote (or a CSS-selector/fragment we don't supply) — NOT
    /// from `href` + `progression` alone. So a record needs BOTH a spine href AND
    /// a non-empty selected-text quote; without the quote the decoration is a
    /// silent no-op + Readium log noise, so we SKIP it. The stored anchor is
    /// never mutated (flag-OFF returns to legacy XPath rendering losslessly).
    nonisolated static func decoration(
        for record: HighlightRecord,
        spineHrefs: [String] = []
    ) -> Decoration? {
        let quote = record.selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quote.isEmpty, let storedHref = spineHref(for: record) else {
            return nil
        }
        // Resolve the legacy stored href to Readium's container-relative spine
        // href (falls back to the raw stored href when no spine list is supplied
        // — e.g. unit tests — or when no match is found).
        let href = resolveHref(storedHref, against: spineHrefs) ?? storedHref
        guard let relative = RelativeURL(path: href) else {
            return nil
        }
        let text = ReadiumShared.Locator.Text(
            after: record.locator.textContextAfter,
            before: record.locator.textContextBefore,
            highlight: record.selectedText
        )
        let locator = ReadiumShared.Locator(
            href: relative,
            mediaType: .xhtml,
            locations: ReadiumShared.Locator.Locations(
                progression: record.locator.progression
            ),
            text: text
        )
        return Decoration(
            id: record.highlightId.uuidString,
            locator: locator,
            style: .highlight(tint: tintColor(for: record.color), isActive: false)
        )
    }

    /// Spine href source precedence: the EPUB anchor's href wins; otherwise the
    /// locator's href. `nil` when neither is present.
    nonisolated static func spineHref(for record: HighlightRecord) -> String? {
        if case let .epub(href, _, _) = record.anchor, !href.isEmpty {
            return href
        }
        if let href = record.locator.href, !href.isEmpty {
            return href
        }
        return nil
    }

    /// Resolves a LEGACY stored spine href (e.g. `chapter1.xhtml`, relative to
    /// the OPF) to Readium's container-relative reading-order href (e.g.
    /// `OEBPS/chapter1.xhtml`) so a decoration's locator matches a real spine
    /// resource. Match precedence:
    ///   1. exact;
    ///   2. a spine href ending in `/<stored>` (suffix) — but ONLY when exactly
    ///      ONE spine href matches;
    ///   3. last-path-component (basename) — likewise ONLY when exactly ONE
    ///      spine href has that basename.
    /// Gate-4 round-2 Medium: an EPUB can have same-named resources in different
    /// directories (`text/ch1.xhtml` vs `alt/ch1.xhtml`), so a first-match guess
    /// on either the suffix or basename branch could mis-anchor a highlight onto
    /// the wrong resource. Both fuzzy branches therefore require a UNIQUE match;
    /// a non-unique match returns `nil` (never guess). Returns `nil` when no
    /// spine list is supplied or no safe match is found — the caller falls back
    /// to the raw stored href. The reverse direction (a Readium-form stored href
    /// against the same list) resolves via the exact branch.
    nonisolated static func resolveHref(_ stored: String, against spineHrefs: [String]) -> String? {
        guard !spineHrefs.isEmpty else { return nil }
        if spineHrefs.contains(stored) { return stored }
        let suffixMatches = spineHrefs.filter { $0.hasSuffix("/" + stored) }
        if suffixMatches.count == 1 { return suffixMatches[0] }
        if suffixMatches.count > 1 { return nil }  // ambiguous — don't guess
        let storedBase = (stored as NSString).lastPathComponent
        guard !storedBase.isEmpty else { return nil }
        let basenameMatches = spineHrefs.filter { ($0 as NSString).lastPathComponent == storedBase }
        return basenameMatches.count == 1 ? basenameMatches[0] : nil
    }

    /// Maps the stored color string to a tint `UIColor`, reusing the existing
    /// `HighlightPaintColor.fill(for:)` — the same named-swatch resolver the
    /// TXT/MD painter uses (designed `NamedHighlightColor` hex stops at 0.4
    /// alpha, yellow fallback for legacy/unknown values). Sharing it keeps the
    /// Readium highlight tint visually consistent with every other format and
    /// avoids a second hex-parsing implementation.
    nonisolated static func tintColor(for colorString: String) -> UIColor {
        HighlightPaintColor.fill(for: colorString)
    }
}
#endif
