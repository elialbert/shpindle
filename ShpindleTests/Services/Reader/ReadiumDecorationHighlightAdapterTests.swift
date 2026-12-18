// Purpose: Feature #42 Phase 1 WI-8 — unit tests for the
// `ReadiumDecorationHighlightAdapter`. Covers the PURE `HighlightRecord` →
// Readium `Decoration` mapping (href-source precedence, text-quote anchoring,
// tint mapping, skip/unsupported), plus the adapter's set-rebuild logic
// (apply/remove/restore recompute the full `"highlights"` group) driven through
// a fake `DecorableNavigator` test double.
//
// The render itself (a live EPUBNavigatorViewController + WKWebView) is exercised
// by device verification, not here — these tests pin the testable seams.
//
// @coordinates-with Shpindle/Services/Reader/ReadiumDecorationHighlightAdapter.swift

import Testing
import Foundation
import UIKit
import ReadiumShared
import ReadiumNavigator
@testable import Shpindle

@MainActor
@Suite("ReadiumDecorationHighlightAdapter (WI-8)")
struct ReadiumDecorationHighlightAdapterTests {

    // MARK: - Fixtures

    private func fingerprint() -> DocumentFingerprint {
        DocumentFingerprint(
            contentSHA256: String(repeating: "e", count: 64),
            fileByteCount: 8192,
            format: .epub
        )
    }

    private func locator(
        href: String? = "chapter1.xhtml",
        progression: Double? = 0.42,
        quote: String? = "selected text",
        before: String? = "context before ",
        after: String? = " context after"
    ) -> Shpindle.Locator {
        Shpindle.Locator(
            bookFingerprint: fingerprint(),
            href: href, progression: progression, totalProgression: nil, cfi: nil,
            page: nil, charOffsetUTF16: nil, charRangeStartUTF16: nil,
            charRangeEndUTF16: nil,
            textQuote: quote, textContextBefore: before, textContextAfter: after
        )
    }

    private func record(
        id: UUID = UUID(),
        anchorHref: String? = nil,
        locatorHref: String? = "chapter1.xhtml",
        selectedText: String = "selected text",
        color: String = "yellow",
        note: String? = nil,
        progression: Double? = 0.42
    ) -> HighlightRecord {
        let anchor: AnnotationAnchor? = anchorHref.map {
            .epub(href: $0, cfi: "", serializedRange: EPUBSerializedRange(
                startContainerPath: "/p[1]", startOffset: 0,
                endContainerPath: "/p[1]", endOffset: 5
            ))
        }
        return HighlightRecord(
            highlightId: id,
            locator: locator(href: locatorHref, progression: progression),
            anchor: anchor,
            profileKey: "default",
            selectedText: selectedText,
            color: color,
            note: note,
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 0)
        )
    }

    // MARK: - Pure mapping: decoration(for:)

    @Test func decoration_mapsHrefTextQuoteAndId() throws {
        let id = UUID()
        let rec = record(id: id, locatorHref: "ch5.xhtml", selectedText: "hello")
        let dec = try #require(ReadiumDecorationHighlightAdapter.decoration(for: rec))
        #expect(dec.id == id.uuidString)
        #expect(dec.locator.href.string == "ch5.xhtml")
        #expect(dec.locator.text.highlight == "hello")
        #expect(dec.locator.text.before == "context before ")
        #expect(dec.locator.text.after == " context after")
        #expect(dec.locator.locations.progression == 0.42)
    }

    @Test func decoration_anchorHrefWinsOverLocatorHref() throws {
        let rec = record(anchorHref: "anchor-ch.xhtml", locatorHref: "locator-ch.xhtml")
        let dec = try #require(ReadiumDecorationHighlightAdapter.decoration(for: rec))
        #expect(dec.locator.href.string == "anchor-ch.xhtml")
    }

    @Test func decoration_fallsBackToLocatorHrefWhenAnchorNil() throws {
        let rec = record(anchorHref: nil, locatorHref: "only-locator.xhtml")
        let dec = try #require(ReadiumDecorationHighlightAdapter.decoration(for: rec))
        #expect(dec.locator.href.string == "only-locator.xhtml")
    }

    // MARK: - Gate-5 fix: legacy href → Readium spine href resolution

    @Test func resolveHref_suffixMatch_addsContainerPrefix() {
        // Legacy stores `chapter1.xhtml` (OPF-relative); Readium's spine href is
        // `OEBPS/chapter1.xhtml` (container-relative) — suffix match resolves it.
        let spine = ["OEBPS/chapter1.xhtml", "OEBPS/chapter2.xhtml"]
        #expect(ReadiumDecorationHighlightAdapter.resolveHref("chapter1.xhtml", against: spine) == "OEBPS/chapter1.xhtml")
    }

    @Test func resolveHref_exactMatch_returnsAsIs() {
        let spine = ["OEBPS/chapter1.xhtml"]
        #expect(ReadiumDecorationHighlightAdapter.resolveHref("OEBPS/chapter1.xhtml", against: spine) == "OEBPS/chapter1.xhtml")
    }

    @Test func resolveHref_basenameMatch_whenNoSuffix() {
        // Different directory prefixes on both sides → basename fallback.
        let spine = ["text/ch1.xhtml"]
        #expect(ReadiumDecorationHighlightAdapter.resolveHref("OPS/ch1.xhtml", against: spine) == "text/ch1.xhtml")
    }

    @Test func resolveHref_noMatch_returnsNil() {
        let spine = ["OEBPS/chapter1.xhtml"]
        #expect(ReadiumDecorationHighlightAdapter.resolveHref("nonexistent.xhtml", against: spine) == nil)
    }

    @Test func resolveHref_ambiguousBasename_returnsNil() {
        // Gate-4 round-2 Medium: two spine items share the basename `ch1.xhtml`
        // in different directories → basename fallback must NOT guess (it could
        // mis-anchor onto the wrong resource), so the stored href that matches
        // neither exactly nor by suffix resolves to nil.
        let spine = ["text/ch1.xhtml", "alt/ch1.xhtml"]
        #expect(ReadiumDecorationHighlightAdapter.resolveHref("OPS/ch1.xhtml", against: spine) == nil)
    }

    @Test func resolveHref_ambiguousSuffix_returnsNil() {
        // Gate-4 round-2 Medium: both `text/ch1.xhtml` and `alt/ch1.xhtml` end
        // with `/ch1.xhtml`, so a bare `ch1.xhtml` suffix-matches BOTH → don't
        // guess, return nil (the suffix branch is uniqueness-guarded too).
        let spine = ["text/ch1.xhtml", "alt/ch1.xhtml"]
        #expect(ReadiumDecorationHighlightAdapter.resolveHref("ch1.xhtml", against: spine) == nil)
    }

    @Test func resolveHref_uniqueSuffix_resolvesEvenWithDeeperPath() {
        // A more-specific stored path that suffix-matches exactly one resource
        // resolves, even if the bare basename would be ambiguous.
        let spine = ["OEBPS/text/ch1.xhtml", "OEBPS/alt/ch1.xhtml"]
        #expect(ReadiumDecorationHighlightAdapter.resolveHref("text/ch1.xhtml", against: spine) == "OEBPS/text/ch1.xhtml")
    }

    @Test func resolveHref_emptySpine_returnsNil() {
        #expect(ReadiumDecorationHighlightAdapter.resolveHref("chapter1.xhtml", against: []) == nil)
    }

    /// End-to-end of the fix: decoration built with spineHrefs uses the RESOLVED
    /// container-relative href so Readium can route it to the spine resource.
    @Test func decoration_resolvesLegacyHrefAgainstSpine() throws {
        let rec = record(anchorHref: "chapter1.xhtml", locatorHref: nil, selectedText: "hello")
        let dec = try #require(ReadiumDecorationHighlightAdapter.decoration(
            for: rec, spineHrefs: ["OEBPS/chapter1.xhtml", "OEBPS/chapter2.xhtml"]
        ))
        #expect(dec.locator.href.string == "OEBPS/chapter1.xhtml")
    }

    /// No spine list (e.g. before the publication is bound) → raw stored href,
    /// preserving the prior behavior the other mapping tests assert.
    @Test func decoration_emptySpine_keepsRawHref() throws {
        let rec = record(anchorHref: "chapter1.xhtml", locatorHref: nil, selectedText: "hello")
        let dec = try #require(ReadiumDecorationHighlightAdapter.decoration(for: rec))
        #expect(dec.locator.href.string == "chapter1.xhtml")
    }

    @Test func decoration_skipsWhenNoHrefAndEmptyText() {
        let rec = record(anchorHref: nil, locatorHref: nil, selectedText: "")
        #expect(ReadiumDecorationHighlightAdapter.decoration(for: rec) == nil)
    }

    @Test func decoration_skipsWhenHrefButEmptyText() {
        // Gate-4 round-1 Low: an href without a text quote is unrenderable —
        // Readium anchors a decoration by the `text.highlight` quote, not by
        // href/progression alone, so an empty-quote record is SKIPPED.
        let rec = record(anchorHref: nil, locatorHref: "ch.xhtml", selectedText: "")
        #expect(ReadiumDecorationHighlightAdapter.decoration(for: rec) == nil)
    }

    @Test func decoration_skipsWhenWhitespaceOnlyText() {
        let rec = record(anchorHref: nil, locatorHref: "ch.xhtml", selectedText: "   \n ")
        #expect(ReadiumDecorationHighlightAdapter.decoration(for: rec) == nil)
    }

    @Test func decoration_nilProgressionStillMaps() throws {
        let rec = record(locatorHref: "ch.xhtml", progression: nil)
        let dec = try #require(ReadiumDecorationHighlightAdapter.decoration(for: rec))
        #expect(dec.locator.locations.progression == nil)
    }

    @Test func decoration_noteDoesNotAffectDecoration() throws {
        let recA = record(id: UUID(), note: nil)
        let recB = record(id: recA.highlightId, note: "a note")
        let decA = try #require(ReadiumDecorationHighlightAdapter.decoration(for: recA))
        let decB = try #require(ReadiumDecorationHighlightAdapter.decoration(for: recB))
        #expect(decA.locator.text.highlight == decB.locator.text.highlight)
        #expect(decA.locator.href.string == decB.locator.href.string)
    }

    @Test func decoration_cjkSelectedTextPreserved() throws {
        let rec = record(locatorHref: "ch.xhtml", selectedText: "被讨厌的勇气")
        let dec = try #require(ReadiumDecorationHighlightAdapter.decoration(for: rec))
        #expect(dec.locator.text.highlight == "被讨厌的勇气")
    }

    @Test func decoration_surrogatePairSelectedTextPreserved() throws {
        let emoji = "highlight 👨‍👩‍👧‍👦 family"
        let rec = record(locatorHref: "ch.xhtml", selectedText: emoji)
        let dec = try #require(ReadiumDecorationHighlightAdapter.decoration(for: rec))
        #expect(dec.locator.text.highlight == emoji)
    }

    // MARK: - Pure mapping: tintColor(for:)

    @Test func tintColor_namedColorsAreDistinctAndNonNil() {
        let yellow = ReadiumDecorationHighlightAdapter.tintColor(for: "yellow")
        let pink = ReadiumDecorationHighlightAdapter.tintColor(for: "pink")
        let green = ReadiumDecorationHighlightAdapter.tintColor(for: "green")
        let blue = ReadiumDecorationHighlightAdapter.tintColor(for: "blue")
        let set = Set([yellow, pink, green, blue])
        #expect(set.count == 4)
    }

    @Test func tintColor_unknownStringFallsBackToYellow() {
        let unknown = ReadiumDecorationHighlightAdapter.tintColor(for: "chartreuse")
        let yellow = ReadiumDecorationHighlightAdapter.tintColor(for: "yellow")
        #expect(unknown == yellow)
    }

    @Test func tintColor_emptyStringFallsBackToYellow() {
        let empty = ReadiumDecorationHighlightAdapter.tintColor(for: "")
        let yellow = ReadiumDecorationHighlightAdapter.tintColor(for: "yellow")
        #expect(empty == yellow)
    }

    // MARK: - Set rebuild via fake DecorableNavigator

    /// Bug #302: attaching the adapter must register the decoration-tap observer
    /// on the `"highlights"` group exactly once, so a tap on a stored highlight
    /// reaches the `.readerHighlightTapped` → popover path. Guards a regression
    /// that drops the `observeDecorationInteractions` call (which the pure
    /// `tapEvent` tests would not catch).
    @Test func attach_registersHighlightsTapObserverOnce() {
        let nav = FakeDecorableNavigator()
        let adapter = ReadiumDecorationHighlightAdapter()
        adapter.attach(navigator: nav, spineHrefs: [])
        // Task 0099: the read-only teammate group is observed alongside it, once.
        #expect(nav.observedGroups.filter { $0 == "highlights" }.count == 1)
        #expect(nav.observedGroups.filter { $0 == "teammate-highlights" }.count == 1)
        #expect(nav.observedGroups.count == 2)
    }

    @Test func attach_doesNotClearTheNewNavigatorBeforeRestoringHighlights() {
        let adapter = ReadiumDecorationHighlightAdapter()
        let emptyNavigator = FakeDecorableNavigator()
        adapter.attach(navigator: emptyNavigator, spineHrefs: [])
        #expect(emptyNavigator.lastGroup == nil)
        adapter.detach()

        let saved = record(id: UUID(), locatorHref: "ch1.xhtml")
        adapter.restore(records: [saved], forHref: nil, using: nil)
        let reopenedNavigator = FakeDecorableNavigator()
        adapter.attach(navigator: reopenedNavigator, spineHrefs: [])
        #expect(reopenedNavigator.lastDecorations.map(\.id) == [saved.highlightId.uuidString])
        #expect(adapter.hasDecorations(in: "/ch1.xhtml"))

        adapter.remove(id: saved.highlightId)
        #expect(reopenedNavigator.lastDecorations.isEmpty)
        #expect(!adapter.hasDecorations(in: "ch1.xhtml"))
    }

    @Test func apply_thenRemove_rebuildsGroup() {
        let nav = FakeDecorableNavigator()
        let adapter = ReadiumDecorationHighlightAdapter()
        adapter.attach(navigator: nav, spineHrefs: [])

        let a = record(id: UUID(), locatorHref: "ch1.xhtml")
        let b = record(id: UUID(), locatorHref: "ch2.xhtml")
        adapter.apply(record: a)
        adapter.apply(record: b)
        #expect(nav.lastGroup == "highlights")
        #expect(Set(nav.lastDecorations.map(\.id)) == Set([a.highlightId.uuidString, b.highlightId.uuidString]))

        adapter.remove(id: a.highlightId)
        #expect(nav.lastDecorations.map(\.id) == [b.highlightId.uuidString])
    }

    @Test func apply_sameId_replacesNotDuplicates() {
        let nav = FakeDecorableNavigator()
        let adapter = ReadiumDecorationHighlightAdapter()
        adapter.attach(navigator: nav, spineHrefs: [])
        let id = UUID()
        adapter.apply(record: record(id: id, color: "yellow"))
        adapter.apply(record: record(id: id, color: "pink"))
        #expect(nav.lastDecorations.count == 1)
    }

    @Test func restore_replacesEntireSet() {
        let nav = FakeDecorableNavigator()
        let adapter = ReadiumDecorationHighlightAdapter()
        adapter.attach(navigator: nav, spineHrefs: [])
        adapter.apply(record: record(id: UUID()))

        let r1 = record(id: UUID(), locatorHref: "x.xhtml")
        let r2 = record(id: UUID(), locatorHref: "y.xhtml")
        adapter.restore(records: [r1, r2], forHref: nil, using: nil)
        #expect(Set(nav.lastDecorations.map(\.id)) == Set([r1.highlightId.uuidString, r2.highlightId.uuidString]))
    }

    @Test func restore_skipsUnsupportedRecords() {
        let nav = FakeDecorableNavigator()
        let adapter = ReadiumDecorationHighlightAdapter()
        adapter.attach(navigator: nav, spineHrefs: [])
        let good = record(id: UUID(), locatorHref: "ch.xhtml", selectedText: "x")
        let bad = record(id: UUID(), anchorHref: nil, locatorHref: nil, selectedText: "")
        adapter.restore(records: [good, bad], forHref: nil, using: nil)
        #expect(nav.lastDecorations.map(\.id) == [good.highlightId.uuidString])
    }

    @Test func removeUnknownId_isNoOpButReapplies() {
        let nav = FakeDecorableNavigator()
        let adapter = ReadiumDecorationHighlightAdapter()
        adapter.attach(navigator: nav, spineHrefs: [])
        let a = record(id: UUID())
        adapter.apply(record: a)
        adapter.remove(id: UUID())  // not in the set
        #expect(nav.lastDecorations.map(\.id) == [a.highlightId.uuidString])
    }

    @Test func operationsWithoutNavigator_doNotCrash() {
        let adapter = ReadiumDecorationHighlightAdapter()
        // No attach() — must not crash; state still tracked.
        adapter.apply(record: record(id: UUID()))
        adapter.remove(id: UUID())
        adapter.restore(records: [], forHref: nil, using: nil)
    }

    // MARK: - Task 0099: teammate overlap routing

    private func teammateItem(id: String = "t1", quote: String, href: String = "chapter1.xhtml") -> TeammateAnnotationDisplay {
        .init(annotation: .init(
            id: id, userId: "u", kind: .highlight, quote: quote, note: nil, href: href,
            progression: 0.4, totalProgression: nil, page: nil, textBefore: nil, textAfter: nil),
              member: TeamMember(id: "u", initial: "S", colorSlot: 4))
    }

    private func teammateStyles(_ nav: FakeDecorableNavigator) -> (highlight: ReadiumTeammateHighlight.Config?, badge: ReadiumTeammateBadge.Config?) {
        let decorations = nav.appliedByGroup[ReadiumDecorationHighlightAdapter.teammateGroup] ?? []
        return (
            decorations.first { $0.style.id == ReadiumTeammateHighlight.styleId }?.style.config as? ReadiumTeammateHighlight.Config,
            decorations.first { $0.style.id == ReadiumTeammateBadge.styleId }?.style.config as? ReadiumTeammateBadge.Config)
    }

    /// Readium activates only ONE decoration per tap, in an order we do not control, so
    /// an overlapped teammate annotation must offer no tap target at all: the tap can
    /// then only reach the user's own highlight.
    @Test func teammate_overlappingOwnHighlight_hasNoTapTarget_andRestoresWhenOwnRemoved() {
        let nav = FakeDecorableNavigator()
        let adapter = ReadiumDecorationHighlightAdapter()
        adapter.attach(navigator: nav, spineHrefs: ["chapter1.xhtml"])
        adapter.setTeammateAnnotations([teammateItem(quote: "Lorem ipsum dolor sit amet")])
        #expect(teammateStyles(nav).highlight?.activable == true)
        #expect(teammateStyles(nav).badge?.activable == true)

        let id = UUID()
        adapter.apply(record: record(id: id, locatorHref: "chapter1.xhtml", selectedText: "Lorem ipsum dolor sit amet"))
        #expect(teammateStyles(nav).highlight?.activable == false)
        // Task 0164: the badge stays tappable so a fully covered teammate is reachable.
        #expect(teammateStyles(nav).badge?.activable == true)

        adapter.remove(id: id)
        #expect(teammateStyles(nav).highlight?.activable == true)
    }

    /// Task 0105 (#108 P3): only the overlapped words lose the tap target; the rest of
    /// the teammate quote stays tappable, anchored by its own text plus context.
    @Test func teammate_partialOverlap_onlyOverlappedRangeIsPassive() {
        let nav = FakeDecorableNavigator()
        let adapter = ReadiumDecorationHighlightAdapter()
        adapter.attach(navigator: nav, spineHrefs: ["chapter1.xhtml"])
        adapter.setTeammateAnnotations([teammateItem(quote: "Lorem ipsum dolor sit amet")])
        adapter.apply(record: record(locatorHref: "chapter1.xhtml", selectedText: "ipsum dolor"))

        let decorations = (nav.appliedByGroup[ReadiumDecorationHighlightAdapter.teammateGroup] ?? [])
            .filter { $0.style.id == ReadiumTeammateHighlight.styleId }
        let parts = decorations.map {
            ($0.locator.text.highlight ?? "", ($0.style.config as? ReadiumTeammateHighlight.Config)?.activable)
        }
        #expect(parts.map(\.0) == ["Lorem ", "ipsum dolor", " sit amet"])
        #expect(parts.map(\.1) == [true, false, true])
        #expect(decorations[1].locator.text.before == "Lorem ")
        #expect(decorations[1].locator.text.after == " sit amet")
        // Every part maps back to the one annotation for the card.
        #expect(decorations.map(\.id).compactMap(ReadiumDecorationHighlightAdapter.teammateAnnotationId) == ["t1", "t1", "t1"])
        #expect(Set(decorations.map(\.id)).count == 3)
        // The badge sits on the (tappable) first part.
        #expect(teammateStyles(nav).badge?.activable == true)
    }

    @Test func teammate_overlapAtStart_badgeStaysTappable() {
        let nav = FakeDecorableNavigator()
        let adapter = ReadiumDecorationHighlightAdapter()
        adapter.attach(navigator: nav, spineHrefs: ["chapter1.xhtml"])
        adapter.apply(record: record(locatorHref: "chapter1.xhtml", selectedText: "Once upon a time, Lorem ipsum"))
        adapter.setTeammateAnnotations([teammateItem(quote: "Lorem ipsum dolor sit amet")])
        let decorations = (nav.appliedByGroup[ReadiumDecorationHighlightAdapter.teammateGroup] ?? [])
            .filter { $0.style.id == ReadiumTeammateHighlight.styleId }
        #expect(decorations.map { $0.locator.text.highlight ?? "" } == ["Lorem ipsum", " dolor sit amet"])
        #expect(teammateStyles(nav).badge?.activable == true)
    }

    /// Task 0123: a 3-character own quote ("the") occurs inside almost any teammate
    /// quote; it must not turn all of those occurrences passive.
    @Test func teammate_shortOwnQuote_doesNotMakeTheTeammateQuotePassive() {
        let nav = FakeDecorableNavigator()
        let adapter = ReadiumDecorationHighlightAdapter()
        adapter.attach(navigator: nav, spineHrefs: ["chapter1.xhtml"])
        adapter.setTeammateAnnotations([teammateItem(quote: "the cat and the other hat")])
        adapter.apply(record: record(locatorHref: "chapter1.xhtml", selectedText: "the"))
        #expect(teammateStyles(nav).highlight?.activable == true)
        #expect(teammateStyles(nav).badge?.activable == true)
        let decorations = (nav.appliedByGroup[ReadiumDecorationHighlightAdapter.teammateGroup] ?? [])
            .filter { $0.style.id == ReadiumTeammateHighlight.styleId }
        #expect(decorations.count == 1)
        // The minimum itself still overlaps.
        let four = TeammateQuoteText("the cat and then")
        #expect(four.overlaps(with: [TeammateQuoteText("then")]).map(four.text) == ["then"])
        #expect(four.overlaps(with: [TeammateQuoteText("the")]).isEmpty)
    }

    /// Task 0123: the minimum holds for a whole-quote match too: a 3-character own
    /// quote equal to (or inside) a teammate's is not a shared passage.
    @Test func quoteText_shortEqualQuotesDoNotOverlap() {
        let short = TeammateQuoteText("the")
        #expect(short.overlaps(with: [TeammateQuoteText("the")]).isEmpty)
        #expect(short.overlaps(with: [TeammateQuoteText("is the one")]).isEmpty)
        // At the minimum the whole quote overlaps.
        let four = TeammateQuoteText("then")
        #expect(four.overlaps(with: [TeammateQuoteText("then")]) == [0..<4])
        #expect(four.overlaps(with: [TeammateQuoteText("and then some")]) == [0..<4])
    }

    /// Task 0123: a teammate quote can span inline elements (`<em>`, links), so its
    /// text has whitespace runs and typography where the elements meet. This checks
    /// the text the adapter hands Readium, on a fake navigator: each part's highlight
    /// with its before/after context spells the whole quote. It does not check that
    /// Readium's own JavaScript anchors the parts in real HTML across elements; that
    /// needs a rendered fixture (not covered, see the task report).
    @Test func teammate_quoteWithTypographyAndLineBreaks_partsSpellTheQuoteWithContext() {
        let nav = FakeDecorableNavigator()
        let adapter = ReadiumDecorationHighlightAdapter()
        adapter.attach(navigator: nav, spineHrefs: ["chapter1.xhtml"])
        let quote = "She said \u{201C}never\u{201D}\n  and then left"
        adapter.setTeammateAnnotations([.init(
            annotation: .init(
                id: "t1", userId: "u", kind: .highlight, quote: quote, note: nil, href: "chapter1.xhtml",
                progression: 0.4, totalProgression: nil, page: nil, textBefore: "Before. ", textAfter: " After."),
            member: TeamMember(id: "u", initial: "S", colorSlot: 4))])
        // The own highlight is typed with straight quotes and one space: same text, other typography.
        adapter.apply(record: record(locatorHref: "chapter1.xhtml", selectedText: "\"never\" and"))

        let parts = (nav.appliedByGroup[ReadiumDecorationHighlightAdapter.teammateGroup] ?? [])
            .filter { $0.style.id == ReadiumTeammateHighlight.styleId }
        #expect(parts.count == 3)
        #expect(parts.map(\.locator.text.highlight).map { $0 ?? "" }.joined() == quote)
        #expect(parts.map { ($0.style.config as? ReadiumTeammateHighlight.Config)?.activable } == [true, false, true])
        for part in parts {
            let text = part.locator.text
            #expect((text.before ?? "") + (text.highlight ?? "") + (text.after ?? "") == "Before. " + quote + " After.")
        }
        // The overlapped part is exactly the span across the quote marks and line break.
        #expect(parts[1].locator.text.highlight == "\u{201C}never\u{201D}\n  and")
    }

    @Test func teammateAnnotationId_parsesPartsAndBadges() {
        typealias A = ReadiumDecorationHighlightAdapter
        #expect(A.teammateAnnotationId(fromDecorationId: "team:abc") == "abc")
        #expect(A.teammateAnnotationId(fromDecorationId: "team:abc:badge") == "abc")
        #expect(A.teammateAnnotationId(fromDecorationId: "team:abc:part2") == "abc")
        #expect(A.teammateAnnotationId(fromDecorationId: "team:abc:partx") == "abc:partx")
        #expect(A.teammateAnnotationId(fromDecorationId: "abc") == nil)
    }

    @Test func teammate_inAnotherChapterOrDisjointText_keepsItsTapTarget() {
        let nav = FakeDecorableNavigator()
        let adapter = ReadiumDecorationHighlightAdapter()
        adapter.attach(navigator: nav, spineHrefs: ["chapter1.xhtml", "chapter2.xhtml"])
        adapter.apply(record: record(locatorHref: "chapter2.xhtml", selectedText: "ipsum dolor"))
        adapter.apply(record: record(locatorHref: "chapter1.xhtml", selectedText: "something else"))
        adapter.setTeammateAnnotations([teammateItem(quote: "Lorem ipsum dolor sit amet")])
        #expect(teammateStyles(nav).highlight?.activable == true)
    }

    @Test func teammate_markup_passiveHasNoClickableBox_activeBadgeOnlyOnSpan() {
        let passive = ReadiumTeammateHighlight.markup(for: .init(hex: 0xAA00FF, activable: false))
        // The only `data-activable` element is parked off-page: nothing in the box is a target.
        #expect(passive.components(separatedBy: "data-activable").count == 2)
        #expect(passive.contains("left:-99999px"))
        let active = ReadiumTeammateHighlight.markup(for: .init(hex: 0xAA00FF, activable: true))
        #expect(active.hasPrefix("<div class=\"vr-tm-hl\" data-activable=\"1\""))

        // The badge must not make the quote-wide bounds box clickable.
        let badge = ReadiumTeammateBadge.markup(for: .init(initial: "S", hex: 0xAA00FF, activable: true))
        #expect(badge.hasPrefix("<div class=\"vr-tm\"><span"))
        #expect(badge.components(separatedBy: "data-activable").count == 2)
        #expect(badge.contains("<span class=\"vr-tm-badge\" data-activable=\"1\""))
    }

    @Test func badgeSlots_stackBadgesOfSharedText() {
        typealias A = ReadiumDecorationHighlightAdapter
        let a = teammateItem(id: "a", quote: "Lorem ipsum dolor sit amet")
        let b = teammateItem(id: "b", quote: "ipsum dolor sit")
        let c = teammateItem(id: "c", quote: "something else entirely")
        let slots = A.badgeSlots(for: [a, b, c], spineHrefs: ["chapter1.xhtml"])
        #expect(slots["a"] == nil)
        #expect(slots["b"] == 1)
        #expect(slots["c"] == nil)
    }

    @Test func badgeMarkup_slotMovesBadgeDownTheMargin() {
        let shifted = ReadiumTeammateBadge.markup(for: .init(initial: "S", hex: 0xAA00FF, activable: true, slot: 2))
        #expect(shifted.contains("margin-top:32px;"))
        #expect(!shifted.contains("left:"))
        let plain = ReadiumTeammateBadge.markup(for: .init(initial: "S", hex: 0xAA00FF, activable: true))
        #expect(!plain.contains("margin-top"))
    }

    @Test func quotesOverlap_cases() {
        typealias A = ReadiumDecorationHighlightAdapter
        #expect(A.quotesOverlap("Lorem ipsum dolor", "ipsum"))
        #expect(A.quotesOverlap("ipsum", "Lorem ipsum dolor"))
        #expect(A.quotesOverlap("one two three", "three four five"))
        #expect(A.quotesOverlap("a  b\nc", "a b c"))
        #expect(!A.quotesOverlap("Lorem ipsum", "completely different"))
        #expect(!A.quotesOverlap("", "x"))
    }

    /// Task 0105 (#108 P3): typography differences between devices must not hide an overlap.
    @Test func quotesOverlap_ignoresTypography() {
        typealias A = ReadiumDecorationHighlightAdapter
        #expect(A.quotesOverlap("\u{201C}It\u{2019}s late,\u{201D} she said", "\"It's late,\" she said"))
        #expect(A.quotesOverlap("extra\u{00AD}ordinary", "an extraordinary day"))
        #expect(A.quotesOverlap("Mr.\u{00A0}Holmes", "said Mr. Holmes"))
        #expect(A.quotesOverlap("wait\u{2014}what\u{2026}", "wait-what... now"))
        #expect(A.quotesOverlap("zero\u{200B}width join", "zerowidth"))
        #expect(!A.quotesOverlap("\u{201C}Hello\u{201D}", "Goodbye"))
    }

    @Test func quoteText_overlapRangesMapBackToTheOriginal() {
        let teammate = TeammateQuoteText("He said \u{201C}no\u{201D} twice")
        let ranges = teammate.overlaps(with: [TeammateQuoteText("\"no\"")])
        #expect(ranges.count == 1)
        #expect(ranges.first.map(teammate.text) == "\u{201C}no\u{201D}")
        // Edges: the other's end is this quote's start, and the reverse.
        let edge = TeammateQuoteText("dolor sit amet")
        #expect(edge.overlaps(with: [TeammateQuoteText("Lorem ipsum dolor")]).map(edge.text) == ["dolor"])
        #expect(edge.overlaps(with: [TeammateQuoteText("amet, consectetur")]).map(edge.text) == ["amet"])
        // Shorter than 3 at an edge is not an overlap.
        #expect(edge.overlaps(with: [TeammateQuoteText("Lorem do")]).isEmpty)
    }

    /// Long quotes stay linear: two 20k-character quotes that share only their
    /// edges are compared without the old quadratic suffix/prefix scan.
    @Test func quoteText_longQuotesAreCheap() {
        let a = TeammateQuoteText(String(repeating: "a", count: 20_000) + "wxyz")
        let b = TeammateQuoteText("wxyz" + String(repeating: "b", count: 20_000))
        let clock = ContinuousClock()
        let elapsed = clock.measure { _ = b.overlaps(with: [a]) }
        #expect(b.overlaps(with: [a]).map(b.text) == ["wxyz"])
        #expect(elapsed < .seconds(1))
    }
}

/// Minimal `DecorableNavigator` double recording the last `apply(decorations:in:)`.
/// `DecorableNavigator` is nonisolated, so the conformance cannot be `@MainActor`;
/// the recording storage is `nonisolated(unsafe)` because the tests drive it
/// single-threaded on the main actor (the adapter that calls `apply` is
/// `@MainActor`).
final class FakeDecorableNavigator: DecorableNavigator, @unchecked Sendable {
    private(set) nonisolated(unsafe) var lastDecorations: [Decoration] = []
    private(set) nonisolated(unsafe) var lastGroup: DecorationGroup?
    /// Bug #302: records every `observeDecorationInteractions` group so a test can
    /// assert the highlights tap-observer is registered exactly once on attach.
    private(set) nonisolated(unsafe) var observedGroups: [DecorationGroup] = []

    func supports(decorationStyle style: Decoration.Style.Id) -> Bool { true }

    /// Task 0099: the latest decorations submitted per group.
    private(set) nonisolated(unsafe) var appliedByGroup: [DecorationGroup: [Decoration]] = [:]

    func apply(decorations: [Decoration], in group: DecorationGroup) {
        lastDecorations = decorations
        lastGroup = group
        appliedByGroup[group] = decorations
    }

    func observeDecorationInteractions(
        inGroup group: DecorationGroup,
        onActivated: @escaping OnActivatedCallback
    ) {
        observedGroups.append(group)
    }
}
