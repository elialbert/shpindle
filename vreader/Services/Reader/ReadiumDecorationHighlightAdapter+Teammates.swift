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

/// Style for the initial badge decoration, with its HTML template.
enum ReadiumTeammateBadge {
    static var styleId: Decoration.Style.Id { "teammate-badge" }
    static let suffix = ":badge"

    struct Config: Hashable { let initial: String; let hex: UInt32 }

    static var template: HTMLDecorationTemplate {
        HTMLDecorationTemplate(
            layout: .bounds,
            element: { decoration in
                let config = decoration.style.config as? Config
                let text = escape(config?.initial ?? "?")
                let hex = String(format: "%06X", config?.hex ?? TeammateColor.fallbackHex)
                return "<div class=\"vr-tm\"><span class=\"vr-tm-badge\" style=\"background:#\(hex)\">\(text)</span></div>"
            },
            stylesheet: """
            .vr-tm { position: relative; pointer-events: none; }
            .vr-tm-badge { position: absolute; left: -3px; top: -9px; min-width: 14px; height: 14px;
                padding: 0 3px; box-sizing: border-box; border-radius: 7px; color: #fff;
                font: 600 9px/14px -apple-system, sans-serif; text-align: center;
                border: 1px solid rgba(255,255,255,.85); }
            """)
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
        let decorations = teammateItems.flatMap { Self.teammateDecorations(for: $0, spineHrefs: spineHrefs) }
        guard teammateApplied || !decorations.isEmpty else { return }
        teammateApplied = !decorations.isEmpty
        navigator.apply(decorations: decorations, in: Self.teammateGroup)
    }

    func observeTeammateInteractions(on navigator: any DecorableNavigator) {
        navigator.observeDecorationInteractions(inGroup: Self.teammateGroup) { event in
            guard let id = Self.teammateAnnotationId(fromDecorationId: event.decoration.id) else { return }
            let rect = event.rect
                ?? event.point.map { CGRect(origin: $0, size: CGSize(width: 1, height: 1)) } ?? .zero
            Task { @MainActor in
                // The user's own highlight wins an overlapped tap and keeps its menu.
                try? await Task.sleep(for: .milliseconds(120))
                guard !OwnHighlightTapRecency.tappedRecently() else { return }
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
        for item: TeammateAnnotationDisplay, spineHrefs: [String] = []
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
        let tint = UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        return [
            Decoration(id: item.decorationId, locator: locator, style: .highlight(tint: tint, isActive: false)),
            Decoration(
                id: item.decorationId + ReadiumTeammateBadge.suffix, locator: locator,
                style: .init(id: ReadiumTeammateBadge.styleId, config: ReadiumTeammateBadge.Config(
                    initial: item.member.initial, hex: hex)))
        ]
    }
}
#endif
