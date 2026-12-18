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
    let onOpenSharedLibrary: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var missing: UpdateEntryRecord?
    /// The teammate row showing its notes (task 0236); closes when another opens.
    @State private var expanded: UUID?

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
        List {
            ForEach(Self.groupedByDay(center.entries), id: \.day) { group in
                Section(Self.dayTitle(group.day)) {
                    ForEach(group.entries) { entry in
                        VStack(alignment: .leading, spacing: 10) {
                            Button { tap(entry) } label: { row(entry) }
                                .buttonStyle(.plain)
                                .accessibilityElement(children: .combine)
                                .accessibilityLabel(Self.accessibilityLabel(for: entry))
                                .accessibilityHint(Self.hint(for: entry))
                                .accessibilityIdentifier("updateRow")
                            if expands(entry), expanded == entry.id {
                                UpdateCenterTeamNotes(
                                    entry: entry, book: localBook(entry), center: center,
                                    onOpenBook: { open(entry) })
                            }
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("updatesList")
    }

    private func row(_ entry: UpdateEntryRecord) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: Self.symbol(for: entry.kind))
                .foregroundStyle(entry.kind == .syncProblem ? Color.orange : Color.accentColor)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(.body.weight(entry.isRead ? .regular : .semibold))
                    .foregroundStyle(.primary)
                Text(Self.detail(for: entry))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(entry.createdAt, style: .time)
                    .font(.caption)
                    .foregroundStyle(.secondary)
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

    static func hint(for entry: UpdateEntryRecord) -> String {
        if entry.kind == .teamAnnotations { return "Shows the new notes" }
        return entry.fingerprintKey == nil ? "" : "Opens the book"
    }

    /// The row's own timestamp already says when a sync problem began, so the detail stays as stored.
    static func detail(for entry: UpdateEntryRecord) -> String { entry.detail }

    static func accessibilityLabel(for entry: UpdateEntryRecord) -> String {
        "\(entry.isRead ? "" : "Unread. ")\(entry.title). \(detail(for: entry)). "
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
