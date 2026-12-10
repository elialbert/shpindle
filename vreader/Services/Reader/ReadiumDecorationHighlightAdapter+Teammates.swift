// Purpose: Teammate annotation decorations for the Readium EPUB navigator (task 0099).
// Teammates' highlights paint in their own decoration group, separate from the
// user's "highlights" group, so they never touch the user's records, the
// HighlightCoordinator or the sync feed. Each annotation draws a tinted box in the
// teammate's colour plus a small initial badge.
//
// @coordinates-with: ReadiumDecorationHighlightAdapter.swift, TeamAnnotations.swift,
//   TeammateAnnotationCard.swift

#if canImport(UIKit)
import Foundation
import UIKit
import ReadiumShared
import ReadiumNavigator

/// Readium activates ONE decoration per tap, in an order we do not control (groups
/// are walked in random order per launch). So own-vs-teammate arbitration is done by
/// markup: a teammate decoration that overlaps one of the user's own highlights is
/// rendered "passive" (nothing clickable inside its bounds), so a tap there can only
/// ever reach the user's own highlight and keeps its menu. Readium falls back to
/// treating every child of a decoration as clickable when it has no
/// `data-activable` element, so a passive decoration carries one that is parked far
/// off-page.
enum ReadiumTeammateClickable {
    static func attribute(_ active: Bool) -> String { active ? " data-activable=\"1\"" : "" }
    static func parked(_ active: Bool) -> String {
        active ? "" : "<i data-activable=\"1\" style=\"position:absolute;left:-99999px;top:0;width:0;height:0\"></i>"
    }
}

/// Style for the tinted teammate highlight (replaces Readium's `.highlight`, whose
/// clickable area cannot be switched off per decoration).
enum ReadiumTeammateHighlight {
    static var styleId: Decoration.Style.Id { "teammate-highlight" }

    struct Config: Hashable { let hex: UInt32; let activable: Bool }

    static var template: HTMLDecorationTemplate {
        HTMLDecorationTemplate(
            layout: .boxes,
            element: { decoration in markup(for: decoration.style.config as? Config) },
            stylesheet: ".vr-tm-hl { border-radius: 3px; box-sizing: border-box; }")
    }

    static func markup(for config: Config?) -> String {
        let hex = String(format: "%06X", config?.hex ?? TeammateColor.fallbackHex)
        let active = config?.activable ?? false
        return "<div class=\"vr-tm-hl\"\(ReadiumTeammateClickable.attribute(active)) "
            + "style=\"background-color:#\(hex)4D !important\">\(ReadiumTeammateClickable.parked(active))</div>"
    }
}

/// Style for the initial badge decoration, with its HTML template.
enum ReadiumTeammateBadge {
    static var styleId: Decoration.Style.Id { "teammate-badge" }
    static let suffix = ":badge"

    struct Config: Hashable { let initial: String; let hex: UInt32; let activable: Bool }

    static var template: HTMLDecorationTemplate {
        HTMLDecorationTemplate(
            layout: .bounds,
            element: { decoration in markup(for: decoration.style.config as? Config) },
            stylesheet: """
            .vr-tm { position: relative; pointer-events: none; }
            .vr-tm-badge { position: absolute; left: -3px; top: -9px; min-width: 14px; height: 14px;
                padding: 0 3px; box-sizing: border-box; border-radius: 7px; color: #fff;
                font: 600 9px/14px -apple-system, sans-serif; text-align: center;
                border: 1px solid rgba(255,255,255,.85); }
            """)
    }

    /// Only the badge `<span>` is clickable, never the (quote-wide) bounds box.
    static func markup(for config: Config?) -> String {
        let text = escape(config?.initial ?? "?")
        let hex = String(format: "%06X", config?.hex ?? TeammateColor.fallbackHex)
        let active = config?.activable ?? false
        return "<div class=\"vr-tm\"><span class=\"vr-tm-badge\"\(ReadiumTeammateClickable.attribute(active)) "
            + "style=\"background:#\(hex)\">\(text)</span>\(ReadiumTeammateClickable.parked(active))</div>"
    }

    nonisolated static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

extension ReadiumDecorationHighlightAdapter {
    static var teammateGroup: DecorationGroup { "teammate-highlights" }

    /// Replaces the teammate set. Empty clears every teammate decoration.
    func setTeammateAnnotations(_ items: [TeammateAnnotationDisplay]) {
        guard items != teammateItems else { return }
        teammateItems = items
        applyTeammateDecorations()
    }

    func applyTeammateDecorations() {
        guard let navigator else { return }
        let own = ownSpans
        let decorations = teammateItems.flatMap {
            Self.teammateDecorations(for: $0, spineHrefs: spineHrefs, own: own)
        }
        guard decorations != teammateSubmitted, teammateApplied || !decorations.isEmpty else { return }
        teammateSubmitted = decorations
        teammateApplied = !decorations.isEmpty
        navigator.apply(decorations: decorations, in: Self.teammateGroup)
    }

    func observeTeammateInteractions(on navigator: any DecorableNavigator) {
        navigator.observeDecorationInteractions(inGroup: Self.teammateGroup) { event in
            guard let id = Self.teammateAnnotationId(fromDecorationId: event.decoration.id) else { return }
            let rect = event.rect
                ?? event.point.map { CGRect(origin: $0, size: CGSize(width: 1, height: 1)) } ?? .zero
            // A teammate decoration that overlaps an own highlight is passive, so this
            // only fires where the user has no highlight of their own.
            Task { @MainActor in
                NotificationCenter.default.post(
                    name: .teammateAnnotationTapped,
                    object: TeammateAnnotationTapEvent(annotationId: id, sourceRect: rect))
            }
        }
    }

    /// `team:<id>` or `team:<id>:badge` back to the annotation id. Nil for anything else.
    nonisolated static func teammateAnnotationId(fromDecorationId id: String) -> String? {
        guard id.hasPrefix(TeammateAnnotationDisplay.decorationPrefix) else { return nil }
        var rest = String(id.dropFirst(TeammateAnnotationDisplay.decorationPrefix.count))
        if rest.hasSuffix(ReadiumTeammateBadge.suffix) { rest.removeLast(ReadiumTeammateBadge.suffix.count) }
        return rest.isEmpty ? nil : rest
    }

    /// A tinted highlight plus a badge, or none when the annotation cannot be anchored.
    nonisolated static func teammateDecorations(
        for item: TeammateAnnotationDisplay, spineHrefs: [String] = [],
        own: [(href: String, quote: String)] = []
    ) -> [Decoration] {
        let annotation = item.annotation
        let quote = annotation.quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quote.isEmpty, let stored = annotation.href else { return [] }
        let href = resolveHref(stored, against: spineHrefs) ?? stored
        guard let relative = RelativeURL(path: href) else { return [] }
        let locator = ReadiumShared.Locator(
            href: relative, mediaType: .xhtml,
            locations: .init(progression: annotation.progression),
            text: .init(after: annotation.textAfter, before: annotation.textBefore, highlight: annotation.quote))
        let hex = TeammateColor.hex(forSlot: item.member.colorSlot)
        // The user's own highlight stays on top and keeps its menu: no tap target here.
        let activable = !own.contains { $0.href == href && quotesOverlap($0.quote, annotation.quote) }
        return [
            Decoration(id: item.decorationId, locator: locator, 
                  style: .init(id: ReadiumTeammateHighlight.styleId,
                               config: ReadiumTeammateHighlight.Config(hex: hex, activable: activable))),
            Decoration(
                id: item.decorationId + ReadiumTeammateBadge.suffix, locator: locator,
                style: .init(id: ReadiumTeammateBadge.styleId, config: ReadiumTeammateBadge.Config(
                    initial: item.member.initial, hex: hex, activable: activable)))
        ]
    }

    /// Whether two quotes from the same resource can share text: one contains the
    /// other, or the end of one is the start of the other (3+ characters). Errs on the
    /// side of "overlaps", which only means the teammate has no tap target there.
    nonisolated static func quotesOverlap(_ first: String, _ second: String) -> Bool {
        func normal(_ text: String) -> String {
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let a = normal(first), b = normal(second)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a.contains(b) || b.contains(a) { return true }
        func edge(_ x: String, _ y: String) -> Bool {
            let limit = min(x.count, y.count)
            guard limit >= 3 else { return false }
            return (3...limit).contains { x.suffix($0) == y.prefix($0) }
        }
        return edge(a, b) || edge(b, a)
    }
}
#endif
