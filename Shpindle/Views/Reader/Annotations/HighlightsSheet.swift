// Purpose: Feature #62 WI-4 — the review half of the annotations-panel
// split: the All / Highlights / Notes / Bookmarks unified card stream.
//
// `HighlightsSheet` is the "revisit reading" sheet. It wraps the shared
// `ReaderSheetChrome` with `title: "Annotations"` and a single designed
// Share/export button in the trailing slot (the #860 `HighlightsSheetV3`
// design — see the import-deferral note below). A horizontally-scrolling
// filter-chip row with per-filter count badges sits over a unified card
// stream rendering `HighlightCardV3` / `StandaloneNoteCard` per
// `AnnotationStreamItem`.
//
// **Import-deferral (Gate-2 round-2 finding 2 / needs-design #963)**:
// the committed design has NO import affordance, so `HighlightsSheet`
// ships ONLY the designed export button. The `AnnotationImporter`
// engine + the import flow are RETAINED (compiled, tested) in
// `HighlightsSheet+Export.swift` as `private` reachable-once-#963-lands
// code — no `.fileImporter` UI, no import button. Import being briefly
// UI-unreachable is a tracked regression (#963), not a silent drop.
//
// The export flow lives in `HighlightsSheet+Export.swift`; the
// count/stream helpers + DEBUG hooks in `HighlightsSheet+Support.swift`.
// Bug #249 / GH #1080 — the per-card delete affordance (the trailing ⋯ menu,
// the inline confirm strip, the left-swipe drawer) is driven by the
// SHEET-owned `rowState` (`NotesRowState`); its actions + card composition
// live in `HighlightsSheet+Delete.swift`.
//
// @coordinates-with: HighlightsSheet+Export.swift, HighlightsSheet+Support.swift,
//   HighlightsSheet+Delete.swift, HighlightAnnotationCard.swift,
//   StandaloneNoteCard.swift, NotesRowState.swift, NotesActionMenu.swift,
//   NotesDeleteConfirm.swift, NotesDeleteRow.swift, AnnotationStreamBuilder.swift,
//   HighlightsSheet+Bookmarks.swift,
//   AnnotationsEmptyStateView.swift, ReaderSheetChrome.swift,
//   HighlightListViewModel.swift, AnnotationListViewModel.swift,
//   `dev-docs/designs/shpindle-fidelity-v1/project/shpindle-notes-delete.jsx`

import SwiftUI
import SwiftData

/// The review annotations sheet — All / Highlights / Notes / Bookmarks.
struct HighlightsSheet: View {
    let bookFingerprintKey: String
    let modelContainer: ModelContainer
    /// The book's TOC — used to resolve each card's chapter label.
    /// Empty for books that ship no TOC; the card meta then degrades to
    /// the page (or nothing) per the design's graceful fallback.
    let tocEntries: [TOCEntry]
    /// Task 0233: the book's title and author, for the export file (empty: the fingerprint key).
    let bookTitle: String
    let bookAuthor: String?
    /// Task 0166: the publication's reading order, so teammate rows merge in
    /// real spine order. Empty for PDF or before the book's spine is read.
    let spineHrefs: [String]
    let theme: ReaderThemeV2
    let onNavigate: (Locator) -> Void
    /// Task 0182: the book's bookmarks (the reader's live list) and the jump
    /// a bookmark row makes (a bookmark jump, not an annotation one).
    let bookmarks: [BookmarkRecord]
    let onBookmarkJump: (Locator) -> Void
    let onDismiss: () -> Void
    /// Task 0223: where the reader is now (nil: no place yet, so no marker and no hiding).
    let currentLocator: Locator?
    /// The chapter fraction on screen (EPUB); nil when the reader did not say.
    let currentVisibleRange: ClosedRange<Double>?
    /// Task 0223: ahead rows stay hidden until shown, once per sheet open (never saved).
    @State var showAhead = false
    /// Task 0164: the teammate annotations the open reader is drawing.
    let teammateFeed: TeammateAnnotationFeed
    @AppStorage(TeamPresenceController.enabledKey) var presenceEnabled = true
    /// Whose annotations the list shows (All / Mine / one teammate).
    @State var person: TeamListPerson = .all

    // `@State` kept `internal` so the `+Export` / `+Support` extensions
    // can read it (the `+Sheets.swift` cross-file pattern).
    @State var activeFilter: HighlightsSheetFilter
    @State var highlightVM: HighlightListViewModel?
    @State var annotationVM: AnnotationListViewModel?
    @State var didLoad = false
    /// Bug #249 — the single per-row interaction state for the delete
    /// affordance. SHEET-owned so at most one row is non-default at a time
    /// (the `shpindle-notes-delete.jsx` `HighlightsSheetV4` invariant).
    @State var rowState: NotesRowState = .resting
    // Export flow state — driven by `HighlightsSheet+Export.swift`.
    @State var isShowingExportShare = false
    @State var exportedFileURL: URL?
    @State var exportMessage: String?
    /// Task 0233: a warning alert is showing; its OK opens the share sheet.
    @State var shareAfterExportAlert = false

    init(
        bookFingerprintKey: String,
        modelContainer: ModelContainer,
        tocEntries: [TOCEntry] = [],
        bookTitle: String = "",
        bookAuthor: String? = nil,
        spineHrefs: [String] = [],
        theme: ReaderThemeV2,
        initialFilter: HighlightsSheetFilter = .all,
        bookmarks: [BookmarkRecord] = [],
        currentLocator: Locator? = nil,
        currentVisibleRange: ClosedRange<Double>? = nil,
        onNavigate: @escaping (Locator) -> Void,
        onBookmarkJump: @escaping (Locator) -> Void = { _ in },
        onDismiss: @escaping () -> Void,
        teammateFeed: TeammateAnnotationFeed = .shared
    ) {
        self.teammateFeed = teammateFeed
        self.currentLocator = currentLocator
        self.currentVisibleRange = currentVisibleRange
        self.bookFingerprintKey = bookFingerprintKey
        self.modelContainer = modelContainer
        self.tocEntries = tocEntries
        self.bookTitle = bookTitle
        self.bookAuthor = bookAuthor
        self.spineHrefs = spineHrefs
        self.theme = theme
        self.onNavigate = onNavigate
        self.bookmarks = bookmarks
        self.onBookmarkJump = onBookmarkJump
        self.onDismiss = onDismiss
        self._activeFilter = State(initialValue: initialFilter)
    }

    // MARK: - Body

    var body: some View {
        ReaderSheetChrome(
            theme: theme,
            title: "Annotations",
            onClose: onDismiss,
            trailing: { exportButton }
        ) {
            VStack(spacing: 0) {
                filterChipRow
                peopleChipRow
                ScrollView {
                    streamBody
                }
            }
        }
        .task {
            guard highlightVM == nil else { return }
            let persistence = PersistenceActor(modelContainer: modelContainer)
            let hVM = HighlightListViewModel(
                bookFingerprintKey: bookFingerprintKey,
                store: persistence,
                totalTextLengthUTF16: nil
            )
            let aVM = AnnotationListViewModel(
                bookFingerprintKey: bookFingerprintKey,
                store: persistence
            )
            await hVM.loadHighlights()
            await aVM.loadAnnotations()
            highlightVM = hVM
            annotationVM = aVM
            didLoad = true
        }
        .sheet(isPresented: $isShowingExportShare) {
            if let url = exportedFileURL {
                ShareActivityView(activityItems: [url])
                    .ignoresSafeArea()
            }
        }
        .alert(
            "Export",
            isPresented: Binding(
                get: { exportMessage != nil },
                set: { if !$0 { exportMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { exportAlertAcknowledged() }
        } message: {
            Text(exportMessage ?? "")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("highlightsSheet")
    }

    // MARK: - Export button (the sole trailing affordance)

    /// The designed Share/export button — `HighlightsSheetV3`'s trailing
    /// slot is exactly one Share button (round-2 finding 2). The import
    /// affordance is deferred to needs-design #963.
    ///
    /// The label is sized to a 44×44pt tap target via `.frame` +
    /// `.contentShape` — the designed 16pt icon stays visually
    /// unchanged, only the hit area meets the HIG / accessibility-audit
    /// minimum (the bare 16pt glyph is otherwise an undersized target).
    @ViewBuilder
    private var exportButton: some View {
        Button {
            Task { await exportAnnotations() }
        } label: {
            Image(systemName: "square.and.arrow.up")
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(Color(theme.accentColor))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Share annotations")
        .accessibilityIdentifier("annotationsExportButton")
    }

    // MARK: - Filter chips

    @ViewBuilder
    private var filterChipRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(HighlightsSheetFilter.allCases) { filter in
                    filterChip(filter)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 6)
        }
    }

    @ViewBuilder
    private func filterChip(_ filter: HighlightsSheetFilter) -> some View {
        let isActive = filter == activeFilter
        Button {
            activeFilter = filter
            dismissRowState()
        } label: {
            HStack(spacing: 6) {
                Text(filter.rawValue)
                    .font(.system(size: 12, weight: .medium))
                Text("\(filterCounts[filter] ?? 0)")
                    .font(.system(size: 10.5))
                    .opacity(0.7)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule().fill(
                            isActive
                                ? Color.black.opacity(theme.isDark ? 0.18 : 0.0)
                                : Color.clear
                        )
                    )
            }
            .foregroundStyle(chipForeground(isActive: isActive))
            .padding(.horizontal, 13)
            .padding(.vertical, 6)
            .background(
                Capsule().fill(chipBackground(isActive: isActive))
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("highlightsSheetFilter\(filter.rawValue)")
    }

    /// Task 0164: All / Mine / each teammate. Only when teammates have rows.
    @ViewBuilder
    private var peopleChipRow: some View {
        let members = MergedAnnotationList.people(in: shownTeammates)
        if !members.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    personChip("Everyone", id: "All", target: .all, member: nil)
                    personChip("Mine", id: "Mine", target: .mine, member: nil)
                    ForEach(members) { member in
                        personChip(member.username ?? "\(member.initial) (teammate)",
                                   id: member.id, target: .teammate(member.id), member: member)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 6)
            }
            .accessibilityIdentifier("highlightsSheetPeopleRow")
        }
    }

    @ViewBuilder
    private func personChip(_ title: String, id: String, target: TeamListPerson, member: TeamMember?) -> some View {
        let isActive = resolvedPerson == target
        Button {
            person = target
            dismissRowState()
        } label: {
            HStack(spacing: 5) {
                if let member { TeammateChip(text: member.initial, colorSlot: member.colorSlot, size: 16) }
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(chipForeground(isActive: isActive))
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Capsule().fill(chipBackground(isActive: isActive)))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("highlightsSheetPerson\(id)")
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private func chipForeground(isActive: Bool) -> Color {
        if isActive {
            return theme.isDark
                ? Color(red: 0x1a / 255, green: 0x18 / 255, blue: 0x15 / 255)
                : Color(red: 0xfc / 255, green: 0xf8 / 255, blue: 0xf0 / 255)
        }
        return Color(theme.inkColor)
    }

    private func chipBackground(isActive: Bool) -> Color {
        if isActive { return Color(theme.inkColor) }
        return Color.primary.opacity(theme.isDark ? 0.06 : 0.04)
    }

    // MARK: - Card stream body

    @ViewBuilder
    private var streamBody: some View {
        let rows = currentRows
        let marks = activeFilter == .bookmarks ? shownBookmarks(person: resolvedPerson) : []
        if !marks.isEmpty {
            positioned(marks, spot: { AnnotationSpot($0.locator) }) { shown, ahead in
                bookmarkRows(shown, ahead: ahead)
            }
        } else if !rows.isEmpty {
            positioned(rows, spot: AnnotationSpot.init) { shown, ahead in
                LazyVStack(spacing: 0) {
                    ForEach(shown) { row in
                        aheadTagged(ahead) { rowView(row) }
                    }
                }
            }
        } else if didLoad {
            AnnotationsEmptyStateView(
                theme: theme,
                accessibilityIdentifier: emptyStateIdentifier,
                art: AnyView(EmptyHighlightsArt(theme: theme)),
                title: emptyTitle(activeFilter),
                body: emptyBody(activeFilter)
            )
        } else {
            Color.clear.frame(height: 1)
        }
    }

    @ViewBuilder
    func rowView(_ row: MergedListRow) -> some View {
        switch row {
        case .own(let item): card(for: item)
        case .teammate(let display): teammateCard(for: display)
        }
    }

    /// One stream row, wrapped in its delete-affordance chrome
    /// (`NotesDeleteRow`). The card-building helpers live in
    /// `HighlightsSheet+Delete.swift`.
    @ViewBuilder
    func card(for item: AnnotationStreamItem) -> some View {
        let phase = rowState.phase(for: item.id)
        NotesDeleteRow(
            theme: theme,
            kind: actionKind(for: item),
            phase: phase,
            onMore: { openMenu(for: item.id) },
            onEdit: { edit(item) },
            onCopy: { copy(item) },
            onDelete: { requestDelete(item) },
            onRevealSwipe: { revealSwipe(for: item.id) },
            onDismiss: { dismissRowState() }
        ) {
            cardContent(for: item, phase: phase)
        }
    }

    /// A teammate's row: read-only; a tap jumps to it like any list jump.
    @ViewBuilder
    func teammateCard(for display: TeammateAnnotationDisplay) -> some View {
        let locator = MergedAnnotationList.jumpLocator(for: display, bookFingerprintKey: bookFingerprintKey)
        TeammateListCard(
            theme: theme,
            display: display,
            metaLabel: MergedAnnotationList.withReplyLabel(
                locator.map(metaLabel(for:)) ?? "", replyTo: display.annotation.replyTo,
                own: highlights, teammates: teammateFeed.displays),
            onJump: {
                guard let locator else { return }
                onNavigate(locator)
                onDismiss()
            }
        )
    }
}
