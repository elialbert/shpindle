// Purpose: Task 0248 — the pure parts of the Updates conversation view: the page label a
// teammate note sits on (the reader's own scrubber label), the sentence or two around its
// quote, and the thread inputs (teammates' notes with their authors, and "me") gathered from
// the caches the Updates sheet can read without opening the book.
//
// Key decisions:
// - The label is never computed here a second way: EPUB asks the book's `ReaderPageMap`
//   (`title(forFraction:)`, what the scrubber shows), PDF asks `PDFProgressHelper.pageLabel`
//   (what the PDF bottom bar shows). Only the fraction may come from a resource span, for a
//   note that has an href and progression but no book-wide fraction.
// - Context is the server's own `text.before` / `text.after` (already on every note), trimmed
//   to a sentence or two. No EPUB resource is read, so PDF notes get it too when they have it.
//
// @coordinates-with: UpdateConversationView.swift, AnnotationPageIndex.swift,
//   ReaderPageMap.swift, AnnotationThreads.swift, TeamUpdateNoteStore.swift

import Foundation

// MARK: - Page label

/// Where each EPUB resource sits in the book: the fraction its first and last positions start
/// at. Lets a note with only `href` + `progression` find its book-wide fraction.
struct ReaderResourceSpans: Codable, Equatable, Sendable {
    struct Span: Codable, Equatable, Sendable {
        let href: String
        let start: Double
        let end: Double
    }

    let spans: [Span]

    /// `resources` is the reading order with each resource's position fractions (the shape
    /// `ReaderPageMap.make` takes). A resource ends where the next one starts.
    init(resources: [(href: String, fractions: [Double])]) {
        let starts: [(href: String, start: Double)] = resources.compactMap { resource in
            resource.fractions.filter(\.isFinite).min().map { (resource.href, min(max($0, 0), 1)) }
        }
        spans = starts.enumerated().map { index, item in
            let end = index + 1 < starts.count ? starts[index + 1].start : 1
            return Span(href: item.href, start: item.start, end: max(item.start, end))
        }
    }

    /// The book-wide fraction of `progression` through `href` (matched the way highlights are:
    /// exact, then a unique suffix or file name). Nil when the resource is unknown.
    func fraction(href: String?, progression: Double?) -> Double? {
        guard let href, !href.isEmpty else { return nil }
        let bare = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map(String.init) ?? href
        guard let resolved = ReadiumDecorationHighlightAdapter.resolveHref(bare, against: spans.map(\.href)),
              let span = spans.first(where: { $0.href == resolved }) else { return nil }
        let within = min(max(progression.flatMap { $0.isFinite ? $0 : nil } ?? 0, 0), 1)
        return span.start + (span.end - span.start) * within
    }
}

/// The page label the reader would show at a note.
enum AnnotationPageLabel {
    /// EPUB: the scrubber's "Page 12 of 340" (or the print page-list's own label) at the
    /// note's book-wide fraction. Nil while no map is available or the note can't be placed.
    static func epub(
        map: ReaderPageMap?, totalProgression: Double?, href: String?, progression: Double?,
        spans: ReaderResourceSpans? = nil
    ) -> String? {
        guard let map, map.count > 0 else { return nil }
        let fraction = totalProgression.flatMap { $0.isFinite ? $0 : nil }
            ?? spans?.fraction(href: href, progression: progression)
        return fraction.flatMap { map.title(forFraction: $0) }
    }

    /// PDF: the bottom bar's "Page 3 of 6" for the note's 0-based page.
    static func pdf(page: Int?, totalPages: Int) -> String? {
        guard let page, page >= 0, page < totalPages else { return nil }
        return PDFProgressHelper.pageLabel(currentPageIndex: page, totalPages: totalPages)
    }

    /// Whether this note needs the resource spans to be placed (no book-wide fraction).
    static func needsSpans(totalProgression: Double?) -> Bool {
        totalProgression.map { !$0.isFinite } ?? true
    }
}

// MARK: - Context

/// The text around a quote, cut to a sentence or two each side.
struct AnnotationQuoteContext: Equatable, Sendable {
    /// Text just before the quote ("…" first when it was cut).
    let before: String?
    /// Text just after the quote ("…" last when it was cut).
    let after: String?

    static let maxSideLength = 200
    static let maxSentences = 2

    /// Nil when neither side has text.
    static func make(before: String?, after: String?) -> AnnotationQuoteContext? {
        let lead = before.flatMap(Self.lead)
        let tail = after.flatMap(Self.tail)
        guard lead != nil || tail != nil else { return nil }
        return AnnotationQuoteContext(before: lead, after: tail)
    }

    /// The last sentence or two of `text`, at most `maxSideLength` characters.
    static func lead(_ text: String) -> String? {
        let clean = collapsed(text)
        guard !clean.isEmpty else { return nil }
        let sentences = sentenceRanges(clean)
        var start = clean.startIndex
        if sentences.count > maxSentences { start = sentences[sentences.count - maxSentences].lowerBound }
        var kept = String(clean[start...])
        var cut = start != clean.startIndex
        if kept.count > maxSideLength {
            kept = String(kept.suffix(maxSideLength))
            // Start at a word, never mid-word.
            if let space = kept.firstIndex(of: " ") { kept = String(kept[kept.index(after: space)...]) }
            cut = true
        }
        kept = kept.trimmingCharacters(in: .whitespaces)
        guard !kept.isEmpty else { return nil }
        return cut ? "\u{2026}" + kept : kept
    }

    /// The first sentence or two of `text`, at most `maxSideLength` characters.
    static func tail(_ text: String) -> String? {
        let clean = collapsed(text)
        guard !clean.isEmpty else { return nil }
        let sentences = sentenceRanges(clean)
        var end = clean.endIndex
        if sentences.count > maxSentences { end = sentences[maxSentences - 1].upperBound }
        var kept = String(clean[..<end])
        var cut = end != clean.endIndex
        if kept.count > maxSideLength {
            kept = String(kept.prefix(maxSideLength))
            if let space = kept.lastIndex(of: " ") { kept = String(kept[..<space]) }
            cut = true
        }
        kept = kept.trimmingCharacters(in: .whitespaces)
        guard !kept.isEmpty else { return nil }
        return cut ? kept + "\u{2026}" : kept
    }

    private static func collapsed(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    private static func sentenceRanges(_ text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .bySentences) { _, range, _, _ in
            ranges.append(range)
        }
        return ranges
    }
}

// MARK: - Thread inputs

/// The teammates' notes and "me" a conversation's thread is built from, read from the caches
/// the reader and the update pull keep (no network).
enum UpdateConversationTeam {
    /// Every teammate note known for the book: the reader's last-known set, the notes the
    /// update pull stored (newer, so they win), and the tapped note itself. Authors come from
    /// `/v1/team` when cached, else from the names the pull stored.
    static func displays(
        cached: TeamAnnotationCache.Entry?, stored: TeamUpdateNoteStore.Entry?, tapped: TeammateAnnotation
    ) -> [TeammateAnnotationDisplay] {
        var byId: [String: TeammateAnnotation] = [:]
        var order: [String] = []
        for note in (cached?.annotations ?? []) + (stored?.annotations ?? []) + [tapped] {
            if byId[note.id] == nil { order.append(note.id) }
            byId[note.id] = note
        }
        var members: [String: TeamMember] = [:]
        for member in cached?.members ?? [] where members[member.id.lowercased()] == nil {
            members[member.id.lowercased()] = member
        }
        let names = stored?.names ?? [:]
        return order.compactMap { id in
            guard let note = byId[id] else { return nil }
            let user = note.userId.lowercased()
            let member = members[user] ?? fallbackMember(id: note.userId, name: names[user] ?? names[note.userId])
            return TeammateAnnotationDisplay(annotation: note, member: member)
        }
    }

    /// A teammate `/v1/team` has not named here: their stored name's first letter, grey.
    static func fallbackMember(id: String, name: String?) -> TeamMember {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(TeamMember.maxUsernameLength)
        let username = trimmed.flatMap { $0.isEmpty ? nil : String($0) }
        return TeamMember(
            id: id, initial: username.flatMap(ShpindexTeamWire.firstCharacter) ?? "?", colorSlot: -1,
            username: username)
    }

    /// You, as your badge shows: your cached `/v1/team` row, else the signed-in account in
    /// grey (as `TeamPresenceController.me`). Nil when signed out.
    static func me(cached: TeamMember?, accountId: String?, accountName: String?) -> TeamMember? {
        if let cached { return cached }
        guard let accountId, !accountId.isEmpty else { return nil }
        let initial = accountName.flatMap(ShpindexTeamWire.firstCharacter) ?? AnnotationThreads.fallbackMyInitial
        return TeamMember(id: accountId.lowercased(), initial: initial, colorSlot: -1, username: accountName)
    }
}
