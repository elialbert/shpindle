// Purpose: Task 0236 — what a teammate row expands to: the new notes and highlights, split
// against this device's saved place in the book exactly as the Annotations sheet does
// (task 0223, `AnnotationReadingSplit`): read ones show their text, then "You are here",
// then the ones ahead of you behind a toggle. The marker shows only when notes lie on both
// sides of the reader (a row wholly behind or wholly ahead has nothing to split). Ahead rows are not built while hidden, so
// their text is neither drawn nor in the accessibility tree; the toggle starts hidden each
// time the row is expanded. With no saved place everything counts as read and no marker shows.
//
// Task 0248: a tap on a note opens its conversation inside Updates (UpdateConversationView).
//
// The strings and accessibility ids match the Annotations sheet's. The sheet's own views
// are tied to its reader theme and state, so this list draws the same parts with system styling.
//
// @coordinates-with: AnnotationReadingSplit.swift, HighlightsSheet+Ahead.swift,
//   UpdateCenterView.swift, TeamUpdateNoteStore.swift

import SwiftUI

/// The read / ahead split for one row's notes. Pure, so it is tested without a view.
enum TeamUpdateNotesSplit {
    struct Result: Equatable {
        let read: [TeammateAnnotation]
        let ahead: [TeammateAnnotation]
        /// False: no saved place, so no marker and nothing is hidden.
        let hasPosition: Bool
    }

    static func make(_ notes: [TeammateAnnotation], position: Locator?, spineHrefs: [String]) -> Result {
        let ordered = notes.sorted { ($0.totalProgression ?? 2, $0.id) < ($1.totalProgression ?? 2, $1.id) }
        let reading = AnnotationReadingSplit(current: position, spineHrefs: spineHrefs)
        guard reading.hasPosition else { return Result(read: ordered, ahead: [], hasPosition: false) }
        let parts = reading.split(ordered) {
            AnnotationSpot(href: $0.href, page: $0.page, progression: $0.progression,
                           totalProgression: $0.totalProgression)
        }
        return Result(read: parts.read, ahead: parts.ahead, hasPosition: true)
    }
}

struct UpdateCenterTeamNotes: View {
    let entry: UpdateEntryRecord
    let book: LibraryBookItem?
    let center: UpdateCenter
    let onOpenBook: () -> Void
    /// Task 0248: a tap on one note opens its conversation (true: the note is ahead of you).
    var onOpenNote: (TeammateAnnotation, Bool) -> Void = { _, _ in }

    private struct Loaded {
        let split: TeamUpdateNotesSplit.Result
        let names: [String: String]
        let chapters: [String: String]
    }

    @State private var loaded: Loaded?
    @State private var showAhead = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let loaded {
                ForEach(loaded.split.read) { noteRow($0, loaded) }
                if loaded.split.hasPosition, !loaded.split.ahead.isEmpty {
                    // The marker only says something where it splits the row (task 0246).
                    if !loaded.split.read.isEmpty { youAreHereMarker }
                    aheadToggle(count: loaded.split.ahead.count)
                    if showAhead {
                        ForEach(loaded.split.ahead) { note in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("AHEAD")
                                    .font(.system(size: 10, weight: .bold))
                                    .tracking(0.8)
                                    .foregroundStyle(Color.accentColor)
                                    .accessibilityLabel("Ahead of you")
                                noteRow(note, loaded, isAhead: true).opacity(0.62)
                            }
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("annotationsAheadRow")
                        }
                    }
                }
            }
            Button("Open book", action: onOpenBook)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("updatesOpenBookButton")
        }
        .padding(.leading, 36)
        .task { await load() }
    }

    private func noteRow(_ note: TeammateAnnotation, _ loaded: Loaded, isAhead: Bool = false) -> some View {
        let who = loaded.names[note.userId.lowercased()] ?? "A teammate"
        return Button { onOpenNote(note, isAhead) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(note.kind == .note ? "\(who) · note" : "\(who) · highlight")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("\u{201C}\(note.quote)\u{201D}")
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                if let text = note.note {
                    Text(text).font(.subheadline).foregroundStyle(.primary)
                }
                if let chapter = loaded.chapters[note.id] {
                    Text(chapter).font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the conversation")
        .accessibilityIdentifier("updatesTeamNote")
    }

    private var youAreHereMarker: some View {
        HStack(spacing: 10) {
            Rectangle().fill(Color.accentColor).frame(height: 1)
            Text("You are here")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .fixedSize()
            Rectangle().fill(Color.accentColor).frame(height: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("You are here. Annotations above are behind you; below are ahead.")
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("annotationsYouAreHere")
    }

    private func aheadToggle(count: Int) -> some View {
        Button {
            showAhead.toggle()
        } label: {
            HStack {
                Text(showAhead ? "\(count) ahead of you — Hide" : "\(count) ahead of you — Show")
                    .font(.system(size: 13, weight: .medium))
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Image(systemName: showAhead ? "eye.slash" : "eye")
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.08)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(showAhead
            ? "Hide \(count) annotations ahead of you"
            : "\(count) annotations ahead of you, hidden to avoid spoilers")
        .accessibilityHint(showAhead ? "" : "Shows them")
        .accessibilityIdentifier("annotationsAheadToggle")
    }

    // MARK: - Loading

    private func load() async {
        guard let bookId = entry.bookServerId else { return }
        let stored = TeamUpdateNoteStore.standard.load(bookId: bookId, entryId: entry.id.uuidString)
        var position: Locator?
        var spine: [String] = []
        var tocEntries: [TOCEntry] = []
        let fingerprint = entry.fingerprintKey.flatMap { DocumentFingerprint(canonicalKey: $0) }
        if let key = entry.fingerprintKey {
            position = await center.savedPosition(fingerprintKey: key)
        }
        // The spine (EPUB) places a note by chapter; without it the book-wide fraction decides.
        if let book, let fingerprint, !(stored?.annotations ?? []).isEmpty, fingerprint.format == .epub {
            let built = await ReaderTOCFactory.buildTOCDetailed(
                format: book.format.lowercased(), fileURL: Self.fileURL(for: book), fingerprint: fingerprint)
            spine = built.spineHrefs
            tocEntries = built.entries
        }
        let split = TeamUpdateNotesSplit.make(stored?.annotations ?? [], position: position, spineHrefs: spine)
        var chapters: [String: String] = [:]
        if let fingerprint {
            for note in split.read + split.ahead {
                guard let locator = Locator.validated(
                    bookFingerprint: fingerprint, href: note.href, progression: note.progression,
                    totalProgression: note.totalProgression, page: note.page) else { continue }
                if let title = ShpindexPositionOfferPrompt.chapterTitle(
                    for: locator, entries: tocEntries, spineHrefs: spine) { chapters[note.id] = title }
            }
        }
        loaded = Loaded(split: split, names: stored?.names ?? [:], chapters: chapters)
    }

    /// Where the library keeps the book's file (the reader's `resolvedFileURL`).
    static func fileURL(for book: LibraryBookItem) -> URL {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ImportedBooks", isDirectory: true)
        let safeName = book.fingerprintKey.replacingOccurrences(of: ":", with: "_")
        let ext = BookFormat(rawValue: book.format.lowercased())?.fileExtensions.first ?? book.format.lowercased()
        return directory.appendingPathComponent(safeName).appendingPathExtension(ext)
    }
}

/// Task 0245: the chapter titles of a session row's notes, in reading order, for its header.
/// EPUB only (the TOC is the source); the book's TOC is built once and kept for the process.
@MainActor
enum TeamRowChapters {
    private struct BookTOC { let spine: [String]; let entries: [TOCEntry] }
    private static var cache: [String: BookTOC] = [:]

    static func titles(for entry: UpdateEntryRecord, book: LibraryBookItem) async -> [String]? {
        guard let bookId = entry.bookServerId, let key = entry.fingerprintKey,
              let fingerprint = DocumentFingerprint(canonicalKey: key), fingerprint.format == .epub,
              let stored = TeamUpdateNoteStore.standard.load(bookId: bookId, entryId: entry.id.uuidString),
              !stored.annotations.isEmpty else { return nil }
        let toc: BookTOC
        if let cached = cache[key] {
            toc = cached
        } else {
            let built = await ReaderTOCFactory.buildTOCDetailed(
                format: book.format.lowercased(), fileURL: UpdateCenterTeamNotes.fileURL(for: book),
                fingerprint: fingerprint)
            toc = BookTOC(spine: built.spineHrefs, entries: built.entries)
            if !toc.entries.isEmpty { cache[key] = toc }
        }
        let ordered = stored.annotations.sorted { ($0.totalProgression ?? 2, $0.id) < ($1.totalProgression ?? 2, $1.id) }
        return ordered.compactMap { note in
            Locator.validated(
                bookFingerprint: fingerprint, href: note.href, progression: note.progression,
                totalProgression: note.totalProgression, page: note.page)
                .flatMap { ShpindexPositionOfferPrompt.chapterTitle(for: $0, entries: toc.entries, spineHrefs: toc.spine) }
        }
    }
}
