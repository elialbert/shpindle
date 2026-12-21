// Purpose: The update center inbox (task 0219): a sheet from the library bell listing what
// sync noticed, grouped by day, newest first.
//
// Key decisions:
// - System list styling and semantic colours only, so dark mode and Dynamic Type come free;
//   rows combine into one VoiceOver element that reads unread state, title and detail.
// - Tapping a book entry opens the book if it is still in the library. A deleted book gets a
//   notice instead of a dead tap; a shared-book entry opens the Shpindex library.
//
// @coordinates-with: UpdateCenter.swift, LibraryView.swift, LibraryNavBar.swift

import SwiftUI

struct UpdateCenterView: View {
    let center: UpdateCenter
    let books: [LibraryBookItem]
    let onOpenBook: (LibraryBookItem) -> Void
    /// Task 0245: a tap on one teammate note opens its book at that note with the card.
    /// Task 0247: the row's id comes along, so Back to Updates can reopen the sheet on it.
    /// The route names the row and note (task 0248's conversation); Back to Updates reopens it.
    var onOpenAnnotation: (LibraryBookItem, UpdateConversationRoute) -> Void = { _, _ in }
    /// Task 0247: the row to open expanded and scroll to (Back to Updates).
    var focusEntry: UUID?
    /// Task 0247: the conversation "Show in Book" left from, shown again on Back to Updates.
    var focusConversation: UpdateConversationRoute?
    let onOpenSharedLibrary: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var missing: UpdateEntryRecord?
    /// The teammate row showing its notes (task 0236); closes when another opens.
    @State private var expanded: UUID?
    /// Task 0245: chapter titles of a teammate row's notes, for its header's second line.
    @State private var chapterRanges: [UUID: String] = [:]
    /// Task 0248: the conversation pushed over the list (Back keeps the list where it was).
    @State private var conversation: UpdateConversationRoute?

    var body: some View {
        NavigationStack {
            Group {
                if center.entries.isEmpty {
                    ContentUnavailableView(
                        "No updates",
                        systemImage: "bell",
                        description: Text("New shared books, progress from your other devices and sync problems show up here.")
                    )
                    .accessibilityIdentifier("updatesEmptyState")
                } else {
                    list
                }
            }
            .navigationDestination(item: $conversation) { route in conversationView(route) }
            .navigationTitle("Updates")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("updatesDoneButton")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Mark all read") { center.markAllRead() }
                        .disabled(center.unreadCount == 0)
                        .accessibilityIdentifier("updatesMarkAllReadButton")
                }
            }
        }
        .accessibilityIdentifier("updatesView")
        .onAppear { center.refresh() }
        .alert(
            "Book not in your library",
            isPresented: Binding(get: { missing != nil }, set: { if !$0 { missing = nil } }),
            presenting: missing
        ) { entry in
            Button("OK", role: .cancel) {}
        } message: { entry in
            Text("\u{201C}\(entry.title)\u{201D} was removed from this device.")
        }
    }

    private var list: some View {
        ScrollViewReader { proxy in
        List {
            ForEach(Self.groupedByDay(center.entries), id: \.day) { group in
                Section(Self.dayTitle(group.day)) {
                    ForEach(group.entries) { entry in
                        VStack(alignment: .leading, spacing: 10) {
                            Button { tap(entry) } label: { row(entry) }
                                .buttonStyle(.plain)
                                .accessibilityElement(children: .combine)
                                .accessibilityLabel(Self.accessibilityLabel(for: entry, chapters: chapterRanges[entry.id]))
                                .accessibilityHint(Self.hint(for: entry))
                                .accessibilityIdentifier("updateRow")
                                .task(id: entry.id) { await loadChapters(entry) }
                            if expands(entry), expanded == entry.id {
                                UpdateCenterTeamNotes(
                                    entry: entry, book: localBook(entry), center: center,
                                    onOpenBook: { open(entry) },
                                    onOpenNote: { note, isAhead in
                                        showConversation(note, in: entry, isAhead: isAhead)
                                    })
                            }
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("updatesList")
        .onAppear {
            // Task 0247: back from a visit, the row the note was opened from is open and in view.
            guard let focusEntry, center.entries.contains(where: { $0.id == focusEntry }) else { return }
            expanded = focusEntry
            proxy.scrollTo(focusEntry, anchor: .top)
            if let focusConversation, focusConversation.entryId == focusEntry, conversation == nil {
                conversation = focusConversation
            }
        }
        }
    }

    private func row(_ entry: UpdateEntryRecord) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: Self.symbol(for: entry.kind))
                .foregroundStyle(entry.kind == .syncProblem ? Color.orange : Color.accentColor)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.title(for: entry))
                    .font(.body.weight(entry.isRead ? .regular : .semibold))
                    .foregroundStyle(.primary)
                Text(Self.subtitle(for: entry, chapters: chapterRanges[entry.id]))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if entry.team == nil {
                    Text(entry.createdAt, style: .time)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if !entry.isRead {
                Circle().fill(Color.accentColor).frame(width: 10, height: 10)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
    }

    private func localBook(_ entry: UpdateEntryRecord) -> LibraryBookItem? {
        entry.fingerprintKey.flatMap { key in books.first { $0.fingerprintKey == key } }
    }

    /// A teammate row with a book here opens its notes first (task 0236); the notes offer the book.
    private func expands(_ entry: UpdateEntryRecord) -> Bool {
        entry.kind == .teamAnnotations && localBook(entry) != nil
    }

    private func tap(_ entry: UpdateEntryRecord) {
        if expands(entry) {
            center.markRead(entry.id)
            expanded = expanded == entry.id ? nil : entry.id
            return
        }
        open(entry)
    }

    /// "Show in Book" from a conversation: mark the row read and hand book and note up. A book that left the
    /// library gets the same notice as the row's other taps.
    private func openNote(_ route: UpdateConversationRoute, in entry: UpdateEntryRecord) {
        center.markRead(entry.id)
        guard let book = localBook(entry) else { missing = entry; return }
        onOpenAnnotation(book, route)
    }

    /// Task 0248: a tap on one note opens its conversation; the row counts as read.
    private func showConversation(_ note: TeammateAnnotation, in entry: UpdateEntryRecord, isAhead: Bool) {
        center.markRead(entry.id)
        guard localBook(entry) != nil else { missing = entry; return }
        conversation = UpdateConversationRoute(entryId: entry.id, note: note, isAhead: isAhead)
    }

    @ViewBuilder
    private func conversationView(_ route: UpdateConversationRoute) -> some View {
        if let entry = center.entries.first(where: { $0.id == route.entryId }), let book = localBook(entry) {
            UpdateConversationView(
                route: route, entry: entry, book: book, center: center,
                onShowInBook: { openNote(route, in: entry) })
        } else {
            ContentUnavailableView("Conversation unavailable", systemImage: "text.bubble",
                                   description: Text("This book or update is no longer here."))
                .accessibilityIdentifier("updatesConversationGone")
        }
    }

    /// Loads the chapter range of a session row (EPUB: from the TOC; other formats show none).
    private func loadChapters(_ entry: UpdateEntryRecord) async {
        guard entry.kind == .teamAnnotations, entry.team != nil, chapterRanges[entry.id] == nil,
              let book = localBook(entry),
              let titles = await TeamRowChapters.titles(for: entry, book: book),
              let range = TeamSessionHeader.chapterRange(titles) else { return }
        chapterRanges[entry.id] = range
    }

    private func open(_ entry: UpdateEntryRecord) {
        center.markRead(entry.id)
        let key = entry.fingerprintKey
        switch Self.tapDestination(for: entry, hasLocalBook: key.map { key in books.contains { $0.fingerprintKey == key } } ?? false) {
        case .book:
            if let key, let book = books.first(where: { $0.fingerprintKey == key }) { onOpenBook(book) }
        case .sharedBook:
            onOpenSharedLibrary()
        case .missingBook:
            missing = entry
        case .none:
            break
        }
    }

    enum TapDestination: Equatable { case book, sharedBook, missingBook, none }

    /// A shared book with no local copy was never downloaded: it opens the Shpindex library, where
    /// it can be fetched. Any other entry whose book is gone says it was removed from this device.
    static func tapDestination(for entry: UpdateEntryRecord, hasLocalBook: Bool) -> TapDestination {
        if hasLocalBook { return .book }
        if entry.kind == .sharedBook { return .sharedBook }
        if entry.fingerprintKey != nil || entry.kind == .sharedBook { return .missingBook }
        return .none
    }

    // MARK: - Presentation helpers

    static func symbol(for kind: UpdateEntryKind) -> String {
        switch kind {
        case .sharedBook: "books.vertical"
        case .positionMoved: "arrow.triangle.2.circlepath"
        case .highlightsMoved: "highlighter"
        case .syncProblem: "exclamationmark.triangle"
        case .teamAnnotations: "text.bubble"
        }
    }

    /// A teammate session's header says who, how many and where (task 0245); other rows keep their title.
    static func title(for entry: UpdateEntryRecord) -> String {
        guard entry.kind == .teamAnnotations, let team = entry.team else { return entry.title }
        return TeamSessionHeader.title(team, book: entry.title)
    }

    /// A session's second line is its chapters and time span; other rows show their stored detail.
    static func subtitle(for entry: UpdateEntryRecord, chapters: String?) -> String {
        guard entry.kind == .teamAnnotations, let team = entry.team else { return detail(for: entry) }
        return TeamSessionHeader.subtitle(team, chapters: chapters)
    }

    static func hint(for entry: UpdateEntryRecord) -> String {
        if entry.kind == .teamAnnotations { return "Shows the new notes" }
        return entry.fingerprintKey == nil ? "" : "Opens the book"
    }

    /// The row's own timestamp already says when a sync problem began, so the detail stays as stored.
    static func detail(for entry: UpdateEntryRecord) -> String { entry.detail }

    static func accessibilityLabel(for entry: UpdateEntryRecord, chapters: String? = nil) -> String {
        if entry.kind == .teamAnnotations, entry.team != nil {
            return "\(entry.isRead ? "" : "Unread. ")\(title(for: entry)). \(subtitle(for: entry, chapters: chapters))"
        }
        return "\(entry.isRead ? "" : "Unread. ")\(entry.title). \(detail(for: entry)). "
            + entry.createdAt.formatted(date: .abbreviated, time: .shortened)
    }

    struct DayGroup { let day: Date; let entries: [UpdateEntryRecord] }

    static func groupedByDay(_ entries: [UpdateEntryRecord], calendar: Calendar = .current) -> [DayGroup] {
        let byDay = Dictionary(grouping: entries) { calendar.startOfDay(for: $0.createdAt) }
        return byDay.keys.sorted(by: >).map { DayGroup(day: $0, entries: byDay[$0] ?? []) }
    }

    static func dayTitle(_ day: Date, calendar: Calendar = .current) -> String {
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(date: .abbreviated, time: .omitted)
    }
}
