// Purpose: The reader's position-offer prompt (task 0101, booksync §16.6): "Your
// iPad is at Chapter 9 (51%). Go there?" with Go and Stay. A small card over the
// page, themed like the reader chrome. It never blocks page turns: only the card
// itself takes touches. Closing it without answering keeps the offer for next open.
//
// @coordinates-with: ReaderContainerView+PositionOffer.swift,
//   PersistenceActor+ShpindexPositionOffer.swift

import SwiftUI

/// The prompt text and the chapter lookup behind it. Pure, so tests can pin it.
enum ShpindexPositionOfferPrompt {
    static let maxChapterLength = 60

    static func message(deviceName: String?, chapter: String?, totalProgression: Double?) -> String {
        let trimmedDevice = deviceName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let device = trimmedDevice.isEmpty ? "other device" : String(trimmedDevice.prefix(40))
        let percent = totalProgression.flatMap { value -> String? in
            guard value.isFinite, (0...1).contains(value) else { return nil }
            return "\(Int((value * 100).rounded()))%"
        }
        var place = chapter?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if place.count > maxChapterLength { place = String(place.prefix(maxChapterLength - 1)) + "…" }
        let where_: String
        switch (place.isEmpty ? nil : place, percent) {
        case let (place?, percent?): where_ = "\(place) (\(percent))"
        case let (place?, nil): where_ = place
        case let (nil, percent?): where_ = percent
        case (nil, nil): where_ = "another place in this book"
        }
        return "Your \(device) is at \(where_). Go there?"
    }

    /// The TOC title for the offered place: by page for PDF ("page N" without a
    /// TOC), by resource href for EPUB (server hrefs are container-relative, TOC
    /// hrefs may be OPF-relative, so the shorter must be a path suffix of the other).
    static func chapterTitle(for locator: Locator, entries: [TOCEntry], spineHrefs: [String]) -> String? {
        if let page = locator.page {
            let title = entries.last(where: { ($0.locator.page ?? Int.max) <= page })?.title
            return title ?? "page \(page + 1)"
        }
        if let index = TOCChapterProgress.epubChapterIndex(at: locator, entries: entries, spineHrefs: spineHrefs),
           entries.indices.contains(index) {
            return entries[index].title
        }
        guard let href = resource(locator.href) else { return nil }
        return entries.last(where: { entry in
            guard let other = resource(entry.locator.href) else { return false }
            return other == href || other.hasSuffix("/" + href) || href.hasSuffix("/" + other)
        })?.title
    }

    private static func resource(_ href: String?) -> String? {
        guard var href, !href.isEmpty else { return nil }
        if let hash = href.firstIndex(of: "#") { href = String(href[..<hash]) }
        while href.hasPrefix("/") { href.removeFirst() }
        return href.isEmpty ? nil : href
    }
}

struct ShpindexPositionOfferBanner: View {
    let message: String
    let theme: ReaderThemeV2
    let onGo: () -> Void
    let onStay: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .foregroundStyle(Color(theme.subColor))
                    .accessibilityHidden(true)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(Color(theme.inkColor))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("positionOffer.message")
                Spacer(minLength: 4)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color(theme.subColor))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Not now")
                .accessibilityIdentifier("positionOffer.close")
            }
            HStack(spacing: 10) {
                Spacer()
                choice("Stay", identifier: "positionOffer.stay", prominent: false, action: onStay)
                choice("Go", identifier: "positionOffer.go", prominent: true, action: onGo)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                // Photo's paper is translucent; the card needs to stay readable.
                .fill(Color(theme == .photo ? theme.backgroundColor : theme.paperColor))
                .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(theme.ruleColor))
        )
        .environment(\.colorScheme, theme.preferredColorScheme)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("positionOffer.banner")
    }

    private func choice(_ title: String, identifier: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color(prominent ? theme.paperColor : theme.inkColor))
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .frame(minWidth: 64, minHeight: 36)
                .background(
                    Capsule().fill(Color(prominent ? theme.inkColor : theme.ruleColor))
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}
